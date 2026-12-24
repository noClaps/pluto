//! Installs and updates language servers, using the tools every Mac has.
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Duration;

#[derive(serde::Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub enum Source {
    /// A project's latest release. `asset` names the file, with `*` for the version.
    Release {
        url: String,
        asset: String,
        program: String,
    },
    /// Packages from the npm registry, installed with Pluto's own JavaScript runtime.
    Npm {
        registry: String,
        package: String,
        runtime: String,
    },
    /// Built with the user's own Go.
    Go {
        proxy: String,
        package: String,
        program: String,
    },
    /// Grammars compiled on this Mac. `archive` has `*` for the version, and `languages` have commas between them.
    Grammars {
        version: String,
        archive: String,
        languages: String,
        #[serde(default)]
        generator: String,
        #[serde(default)]
        checker: String,
    },
}

#[derive(serde::Deserialize)]
struct Release {
    tag_name: String,
    assets: Vec<Asset>,
}
#[derive(serde::Deserialize)]
struct Asset {
    name: String,
    size: u64,
    digest: Option<String>,
    browser_download_url: String,
}
#[derive(serde::Serialize, serde::Deserialize)]
struct Installed {
    version: String,
    folder: String,
}

pub fn io(e: std::io::Error) -> String {
    e.to_string()
}
pub fn run_tool(c: &mut Command) -> Result<Vec<u8>, String> {
    let o = c.stdin(Stdio::null()).output().map_err(|e| e.to_string())?;
    if o.status.success() {
        return Ok(o.stdout);
    }
    let e = String::from_utf8_lossy(&o.stderr);
    Err(e
        .lines()
        .rev()
        .find(|l| !l.trim().is_empty())
        .unwrap_or("It failed without saying why.")
        .trim()
        .to_string())
}
pub fn curl() -> Command {
    let mut c = Command::new("/usr/bin/curl");
    c.args([
        "-fsSL",
        "--proto",
        "=https,file",
        "--proto-redir",
        "=https",
        "--connect-timeout",
        "20",
        "--speed-limit",
        "500",
        "--speed-time",
        "30",
        "-A",
        "Pluto",
    ]);
    c
}
pub fn fetch<T: serde::de::DeserializeOwned>(url: &str) -> Result<T, String> {
    serde_json::from_slice(&run_tool(curl().arg(url))?).map_err(|e| format!("{url} gave an unexpected answer: {e}"))
}
fn matches(pattern: &str, name: &str) -> bool {
    match pattern.split_once('*') {
        Some((a, b)) => name.len() >= a.len() + b.len() && name.starts_with(a) && name.ends_with(b),
        None => pattern == name,
    }
}

fn download(asset: &Asset, to: &Path, progress: &mut dyn FnMut(f64)) -> Result<(), String> {
    let digest = asset
        .digest
        .as_deref()
        .and_then(|d| d.strip_prefix("sha256:"))
        .ok_or("Its download has no checksum to verify it with.")?;
    let mut child = curl()
        .arg("-o")
        .arg(to)
        .arg(&asset.browser_download_url)
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| e.to_string())?;
    let status = loop {
        if let Some(s) = child.try_wait().map_err(|e| e.to_string())? {
            break s;
        }
        progress(
            fs::metadata(to)
                .map_or(0.0, |m| m.len() as f64 / asset.size.max(1) as f64)
                .min(1.0),
        );
        std::thread::sleep(Duration::from_millis(100));
    };
    if !status.success() {
        return Err("The download failed. Check your connection.".into());
    }
    let sum = run_tool(Command::new("/usr/bin/shasum").args(["-a", "256"]).arg(to))?;
    if String::from_utf8_lossy(&sum).split(' ').next() != Some(digest) {
        return Err("The download did not match its published checksum, so it was not used.".into());
    }
    Ok(())
}

fn find(folder: &Path, name: &str) -> Option<PathBuf> {
    let entries: Vec<_> = fs::read_dir(folder).ok()?.flatten().map(|e| e.path()).collect();
    entries
        .iter()
        .find(|p| p.is_file() && p.file_name().is_some_and(|n| n == name))
        .cloned()
        .or_else(|| {
            entries
                .iter()
                .filter(|p| p.is_dir() && !p.is_symlink())
                .find_map(|p| find(p, name))
        })
}

/// Gets the newest version unless it is there already. The old one stays until Pluto next starts, since it may be running.
pub fn run(source: &Source, folder: &Path, path: &str, progress: &mut dyn FnMut(f64)) -> Result<(), String> {
    fs::create_dir_all(folder).map_err(io)?;
    let record = folder.join("installed.json");
    let old: Option<Installed> = fs::read(&record)
        .ok()
        .and_then(|b| serde_json::from_slice(&b).ok())
        .filter(|i: &Installed| folder.join(&i.folder).is_dir());
    let current = |v: &str| old.as_ref().is_some_and(|o| o.version == v);
    let new = folder.join(format!("new-{}", std::process::id()));
    if new.exists() {
        fs::remove_dir_all(&new).map_err(io)?
    }
    let result = (|| {
        let version;
        match source {
            Source::Release { url, asset, program } => {
                let r: Release = fetch(url)?;
                version = r.tag_name;
                if current(&version) {
                    return Ok(None);
                }
                fs::create_dir_all(&new).map_err(io)?;
                let a = r
                    .assets
                    .iter()
                    .find(|a| matches(asset, &a.name))
                    .ok_or("The latest release has nothing for this Mac.")?;
                let (file, target) = (new.join("download"), new.join(program));
                download(a, &file, progress)?;
                if a.name.ends_with(".tar.gz") || a.name.ends_with(".tar.xz") {
                    run_tool(Command::new("/usr/bin/tar").arg("-xf").arg(&file).arg("-C").arg(&new))?;
                } else if a.name.ends_with(".zip") {
                    run_tool(Command::new("/usr/bin/ditto").args(["-x", "-k"]).arg(&file).arg(&new))?;
                } else if a.name.ends_with(".gz") {
                    let packed = fs::File::open(&file).map_err(io)?;
                    let out = Command::new("/usr/bin/gunzip")
                        .arg("-c")
                        .stdin(packed)
                        .output()
                        .map_err(io)?;
                    if !out.status.success() {
                        return Err("The download could not be unpacked.".into());
                    }
                    let out = out.stdout;
                    fs::write(&target, out).map_err(io)?;
                } else {
                    fs::rename(&file, &target).map_err(io)?;
                }
                // A path leaves the program where it is, for one that needs the files around it.
                let found = if target.is_file() {
                    target.clone()
                } else {
                    find(&new, program).ok_or("The download does not contain the program.")?
                };
                if found != target {
                    fs::rename(found, &target).map_err(io)?;
                }
                if file.exists() {
                    fs::remove_file(&file).map_err(io)?;
                }
                use std::os::unix::fs::PermissionsExt;
                fs::set_permissions(&target, fs::Permissions::from_mode(0o755)).map_err(io)?;
            }
            Source::Npm {
                registry,
                package,
                runtime,
            } => {
                #[derive(serde::Deserialize)]
                struct Latest {
                    version: String,
                }
                version = fetch::<Latest>(&format!("{registry}/{package}/latest"))?.version;
                if current(&version) {
                    return Ok(None);
                }
                fs::create_dir_all(&new).map_err(io)?;
                fs::write(
                    new.join("package.json"),
                    serde_json::json!({ "private": true, "dependencies": { package: version } }).to_string(),
                )
                .map_err(io)?;
                // No install scripts: packages only get to run as the server itself.
                run_tool(
                    Command::new(runtime)
                        .args(["install", "--production", "--ignore-scripts", "--registry", registry])
                        .current_dir(&new)
                        .env("PATH", path)
                        .env("BUN_INSTALL_CACHE_DIR", folder.join("cache")),
                )?;
                let _ = fs::remove_dir_all(folder.join("cache"));
            }
            Source::Go {
                proxy,
                package,
                program,
            } => {
                #[derive(serde::Deserialize)]
                #[serde(rename_all = "PascalCase")]
                struct Latest {
                    version: String,
                }
                version = fetch::<Latest>(&format!("{proxy}/{package}/@latest"))?.version;
                if current(&version) {
                    return Ok(None);
                }
                fs::create_dir_all(&new).map_err(io)?;
                run_tool(
                    Command::new("/usr/bin/env")
                        .args(["go", "install", &format!("{package}@{version}")])
                        .current_dir(&new)
                        .env("PATH", path)
                        .env("GOBIN", &new)
                        .env("GOFLAGS", ""),
                )?;
                if !new.join(program).is_file() {
                    return Err("Go built nothing.".into());
                }
            }
            Source::Grammars {
                version: wanted,
                archive,
                languages,
                generator,
                checker,
            } => {
                version = wanted.clone();
                if current(&version) {
                    return Ok(None);
                }
                if !crate::grammars::is_version(&version) {
                    return Err("Neovim’s list gave an unexpected version.".into());
                }
                fs::create_dir_all(&new).map_err(io)?;
                let old = old.as_ref().map(|o| folder.join(&o.folder));
                let languages: Vec<&str> = languages.split(',').collect();
                crate::grammars::build(
                    &archive.replace('*', &version),
                    &languages,
                    old.as_deref(),
                    &new,
                    &crate::grammars::Tools {
                        generator,
                        checker,
                        path,
                    },
                    progress,
                )?;
            }
        }
        Ok(Some(version))
    })();
    match result {
        Ok(Some(version)) => {
            let name: String = version
                .chars()
                .map(|c| {
                    if c.is_ascii_alphanumeric() || ".-_".contains(c) {
                        c
                    } else {
                        '-'
                    }
                })
                .collect();
            let name = format!("v-{name}");
            if folder.join(&name).exists() {
                fs::remove_dir_all(folder.join(&name)).map_err(io)?
            }
            fs::rename(&new, folder.join(&name)).map_err(io)?;
            let part = folder.join("installed.part");
            fs::write(&part, serde_json::to_vec(&Installed { version, folder: name }).unwrap()).map_err(io)?;
            fs::rename(part, record).map_err(io)
        }
        other => {
            if new.exists() {
                let _ = fs::remove_dir_all(&new);
            }
            other.map(drop)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    /// A release served from disk, in each form servers are published in.
    #[test]
    fn releases() {
        let dir = std::env::temp_dir().join(format!("pluto-install-{}", std::process::id()));
        fs::create_dir_all(dir.join("in/deep")).unwrap();
        fs::write(dir.join("in/deep/tool"), "#!/bin/sh\necho hi\n").unwrap();
        fs::copy(dir.join("in/deep/tool"), dir.join("tool")).unwrap();
        run_tool(
            Command::new("/usr/bin/tar")
                .args(["-czf"])
                .arg(dir.join("t-1.tar.gz"))
                .arg("-C")
                .arg(dir.join("in"))
                .arg("deep"),
        )
        .unwrap();
        run_tool(
            Command::new("/usr/bin/ditto")
                .args(["-c", "-k"])
                .arg(dir.join("in"))
                .arg(dir.join("t-1.zip")),
        )
        .unwrap();
        fs::write(
            dir.join("t-1.gz"),
            run_tool(Command::new("/usr/bin/gzip").arg("-c").arg(dir.join("tool"))).unwrap(),
        )
        .unwrap();
        fs::copy(dir.join("tool"), dir.join("t-1-plain")).unwrap();
        for (i, name) in ["t-1.tar.gz", "t-1.zip", "t-1.gz", "t-1-plain"].into_iter().enumerate() {
            let sum = String::from_utf8(
                run_tool(Command::new("/usr/bin/shasum").args(["-a", "256"]).arg(dir.join(name))).unwrap(),
            )
            .unwrap();
            let sum = sum.split(' ').next().unwrap();
            let release = |tag: &str, sum: &str| {
                fs::write(dir.join("latest"), serde_json::json!({ "tag_name": tag, "assets": [{ "name": name, "size": 1, "digest": format!("sha256:{sum}"), "browser_download_url": format!("file://{}", dir.join(name).display()) }] }).to_string()).unwrap()
            };
            let source = Source::Release {
                url: format!("file://{}", dir.join("latest").display()),
                asset: name.replace('1', "*"),
                program: "tool".into(),
            };
            let to = dir.join(format!("out{i}"));
            release("v/1", sum);
            run(&source, &to, "", &mut |_| {}).unwrap();
            assert_eq!(
                run_tool(&mut Command::new(to.join("v-v-1/tool"))).unwrap(),
                b"hi\n",
                "{name}"
            );
            // A program given with its path stays there.
            if i < 2 {
                let (there, kept) = (
                    Source::Release {
                        url: format!("file://{}", dir.join("latest").display()),
                        asset: name.into(),
                        program: "deep/tool".into(),
                    },
                    dir.join(format!("kept{i}")),
                );
                run(&there, &kept, "", &mut |_| {}).unwrap();
                assert!(kept.join("v-v-1/deep/tool").is_file())
            }
            // A bad checksum leaves the working version alone.
            release("v2", "00");
            assert!(run(&source, &to, "", &mut |_| {}).unwrap_err().contains("checksum"));
            let i: Installed = serde_json::from_slice(&fs::read(to.join("installed.json")).unwrap()).unwrap();
            assert_eq!(i.version, "v/1");
            assert_eq!(fs::read_dir(&to).unwrap().count(), 2);
            release("v3", sum);
            run(&source, &to, "", &mut |_| {}).unwrap();
            assert!(to.join("v-v3/tool").is_file());
        }
        fs::remove_dir_all(dir).unwrap();
    }
}
