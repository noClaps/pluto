//! Builds newer grammars on this Mac, from the versions and queries Neovim's tree-sitter plugin pins together.
use crate::install::{curl, fetch, io, run_tool};
use std::fs;
use std::path::Path;
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant};

/// Where one grammar comes from.
#[derive(Clone, Debug, PartialEq)]
struct Pin {
    url: String,
    revision: String,
    location: String,
    generate: bool,
}
impl Pin {
    fn source(&self) -> String {
        format!("{} {}", self.url, self.revision)
    }
    fn line(&self) -> String {
        format!("{} {}", self.source(), self.location)
    }
}
/// What Pluto's own part of the work needs.
pub struct Tools<'a> {
    pub generator: &'a str,
    pub checker: &'a str,
    pub path: &'a str,
}

const KINDS: [&str; 4] = ["highlights", "injections", "folds", "locals"];

/// Reads one language from Neovim's list, which is a Lua table laid out by a formatter.
/// Only a list that is itself on this Mac may name sources that are.
fn pin(list: &str, language: &str, local: bool) -> Result<Pin, String> {
    let missing = || format!("Neovim’s list has no usable entry for {language}.");
    let start = list.find(&format!("\n  {language} = {{\n")).ok_or_else(missing)? + 1;
    let block = &list[start..start + list[start..].find("\n  },").ok_or_else(missing)?];
    let value = |key: &str| {
        block
            .lines()
            .find_map(|l| l.trim().strip_prefix(key)?.strip_prefix(" = "))
            .map(|v| v.trim_end_matches(',').trim_matches(['\'', '"']).to_string())
    };
    let p = Pin {
        url: value("url").ok_or_else(missing)?,
        revision: value("revision").ok_or_else(missing)?,
        location: value("location").unwrap_or(".".into()),
        generate: value("generate").as_deref() == Some("true"),
    };
    let plain = |s: &str| {
        !s.starts_with(['-', '/'])
            && !s.split('/').any(|p| p == "..")
            && s.chars().all(|c| c.is_ascii_alphanumeric() || "._-/".contains(c))
    };
    let known = p
        .url
        .strip_prefix("https://github.com/")
        .or_else(|| p.url.strip_prefix("https://gitlab.com/"))
        .or_else(|| p.url.strip_prefix("https://codeberg.org/"));
    let known = known.or_else(|| p.url.strip_prefix("file:///").filter(|_| local));
    if known.is_some_and(plain) && plain(&p.revision) && plain(&p.location) {
        Ok(p)
    } else {
        Err(missing())
    }
}

/// Like `run_tool`, but stops what takes too long.
fn limited(c: &mut Command, seconds: u64) -> Result<(), String> {
    let log = tempfile()?;
    let mut child = c
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(log.1)
        .spawn()
        .map_err(io)?;
    let end = Instant::now() + Duration::from_secs(seconds);
    let status = loop {
        if let Some(s) = child.try_wait().map_err(io)? {
            break Some(s);
        }
        if Instant::now() > end {
            let _ = child.kill();
            let _ = child.wait();
            break None;
        }
        std::thread::sleep(Duration::from_millis(10));
    };
    let said = fs::read(&log.0).unwrap_or_default();
    let _ = fs::remove_file(&log.0);
    match status {
        Some(s) if s.success() => Ok(()),
        None => Err("It took too long.".into()),
        Some(_) => {
            let e = String::from_utf8_lossy(&said);
            Err(e
                .lines()
                .find(|l| l.contains("error:"))
                .or(e.lines().rev().find(|l| !l.trim().is_empty()))
                .unwrap_or("It stopped without saying why.")
                .trim()
                .to_string())
        }
    }
}
fn tempfile() -> Result<(std::path::PathBuf, fs::File), String> {
    static NEXT: AtomicUsize = AtomicUsize::new(0);
    let p = std::env::temp_dir().join(format!(
        "pluto-tool-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ));
    let f = fs::File::create(&p).map_err(io)?;
    Ok((p, f))
}
/// Downloads and unpacks an archive of a repository.
fn unpack(url: &str, to: &Path) -> Result<(), String> {
    fs::create_dir_all(to).map_err(io)?;
    let file = to.join("download.tar.gz");
    run_tool(curl().args(["--retry", "2", "-o"]).arg(&file).arg(url))?;
    run_tool(
        Command::new("/usr/bin/tar")
            .args(["-xzf"])
            .arg(&file)
            .args(["--strip-components", "1", "-C"])
            .arg(to),
    )?;
    fs::remove_file(file).map_err(io)
}
/// A language's queries and the ones they build on, which are in other folders.
fn folders(queries: &Path, language: &str, found: &mut Vec<String>) {
    if found.iter().any(|f| f == language) || !queries.join(language).is_dir() {
        return;
    }
    found.push(language.into());
    for k in KINDS {
        let own = fs::read_to_string(queries.join(language).join(format!("{k}.scm"))).unwrap_or_default();
        for l in own.lines().take(5) {
            if let Some(names) = l.strip_prefix("; inherits:") {
                for n in names.split(',') {
                    let n = n.trim().trim_matches(['(', ')']);
                    if !n.contains(['/', '.']) {
                        folders(queries, n, found)
                    }
                }
            }
        }
    }
}

/// What Neovim's list has now: {"version", "pins": {language: {"source", "generate"}}, "files": {query file: Git's name for its contents}}.
/// Only reads the list, so that the user can be asked before anything is downloaded.
pub fn versions(latest: &str, list: &str, tree: &str, languages: &[&str]) -> Result<serde_json::Value, String> {
    #[derive(serde::Deserialize)]
    struct Latest {
        sha: String,
    }
    #[derive(serde::Deserialize)]
    struct Tree {
        tree: Vec<Entry>,
        #[serde(default)]
        truncated: bool,
    }
    #[derive(serde::Deserialize)]
    struct Entry {
        path: String,
        sha: String,
    }
    let version = fetch::<Latest>(latest)?.sha;
    if !is_version(&version) {
        return Err("Neovim’s list gave an unexpected version.".into());
    }
    let text = String::from_utf8(run_tool(curl().arg(list.replace('*', &version)))?).map_err(|e| e.to_string())?;
    let files: Tree = fetch(&tree.replace('*', &version))?;
    if files.truncated {
        return Err("Neovim’s list of queries is too long.".into());
    }
    let pins: serde_json::Map<_, _> = languages
        .iter()
        .filter_map(|l| {
            pin(&text, l, list.starts_with("file:")).ok().map(|p| {
                (
                    l.to_string(),
                    serde_json::json!({ "source": p.line(), "generate": p.generate }),
                )
            })
        })
        .collect();
    let files: serde_json::Map<_, _> = files
        .tree
        .into_iter()
        .filter(|f| KINDS.iter().any(|k| f.path.ends_with(&format!("/{k}.scm"))))
        .map(|f| (f.path, f.sha.into()))
        .collect();
    Ok(serde_json::json!({ "version": version, "pins": pins, "files": files }))
}
pub fn is_version(s: &str) -> bool {
    !s.is_empty() && s.chars().all(|c| c.is_ascii_alphanumeric())
}

/// Fills `new` with a folder for each language and one for their queries. If one can't be built or fails its check, none is used,
/// since they belong together. The archive holds both the list of versions and the queries written for them.
pub fn build(
    archive: &str,
    languages: &[&str],
    old: Option<&Path>,
    new: &Path,
    tools: &Tools,
    progress: &mut dyn FnMut(f64),
) -> Result<(), String> {
    run_tool(Command::new("/usr/bin/xcode-select").arg("-p"))
        .map_err(|_| "Compiling needs Apple’s command line tools. Install them with “xcode-select --install”.")?;
    let work = new.join("work");
    unpack(archive, &work.join("neovim"))?;
    progress(0.2);
    let list = fs::read_to_string(work.join("neovim/lua/nvim-treesitter/parsers.lua"))
        .map_err(|_| "Neovim’s list of grammars has moved.")?;
    let queries = work.join("neovim/runtime/queries");
    let mut used = vec![];
    for l in languages {
        folders(&queries, l, &mut used)
    }
    for f in used {
        fs::create_dir_all(new.join("queries").join(&f)).map_err(io)?;
        for k in KINDS {
            let q = Path::new(&f).join(format!("{k}.scm"));
            if queries.join(&q).is_file() {
                fs::copy(queries.join(&q), new.join("queries").join(&q)).map_err(io)?;
            }
        }
    }
    for (i, l) in languages.iter().enumerate() {
        let p = pin(&list, l, archive.starts_with("file:"))?;
        let to = new.join(l);
        let library = to.join("parser.dylib");
        fs::create_dir_all(&to).map_err(io)?;
        // When only its queries changed, it is not compiled again.
        let same = old.map(|o| o.join(l)).filter(|f| {
            fs::read_to_string(f.join("source")).is_ok_and(|s| s == p.line()) && f.join("parser.dylib").is_file()
        });
        if let Some(f) = same {
            fs::copy(f.join("parser.dylib"), &library).map_err(io)?;
        } else {
            let place = work.join(
                p.source()
                    .chars()
                    .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
                    .collect::<String>(),
            );
            if !place.is_dir() {
                unpack(&format!("{}/archive/{}.tar.gz", p.url, p.revision), &place)?;
            }
            progress(0.2 + 0.8 * (i as f64 + 0.4) / languages.len() as f64);
            let from = place.join(&p.location);
            let src = from.join("src");
            if !src.join("parser.c").is_file() {
                if tools.generator.is_empty() {
                    return Err("The tree-sitter program is missing.".into());
                }
                limited(
                    Command::new(tools.generator)
                        .args(["generate", "--js-runtime", "native"])
                        .current_dir(&from)
                        .env("PATH", tools.path),
                    600,
                )?;
            }
            let mut c = Command::new("/usr/bin/xcrun");
            c.args(["clang", "-O2", "-w", "-std=gnu11", "-dynamiclib", "-I"])
                .arg(&src)
                .arg("-o")
                .arg(&library)
                .arg(src.join("parser.c"))
                .env("PATH", tools.path);
            if src.join("scanner.c").is_file() {
                c.arg(src.join("scanner.c"));
            }
            limited(&mut c, 600)?;
        }
        fs::write(to.join("source"), p.line()).map_err(io)?;
        limited(Command::new(tools.checker).arg("--check-grammar").arg(new).arg(l), 60)?;
        progress(0.2 + 0.8 * (i as f64 + 1.0) / languages.len() as f64);
    }
    fs::remove_dir_all(work).map_err(io)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::install::{Source, run};
    const PARSER: &str = "int tree_sitter_a(void) { return VALUE; }\n";
    /// Neovim's list and two grammars that belong together, served from disk.
    #[test]
    fn grammars() {
        let dir = std::env::temp_dir().join(format!("pluto-grammars-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let write = |p: &str, s: &str| {
            let p = dir.join(p);
            fs::create_dir_all(p.parent().unwrap()).unwrap();
            fs::write(p, s).unwrap()
        };
        let pack = |folder: &str, to: &str| {
            let to = dir.join(to);
            fs::create_dir_all(to.parent().unwrap()).unwrap();
            run_tool(
                Command::new("/usr/bin/tar")
                    .arg("-czf")
                    .arg(to)
                    .arg("-C")
                    .arg(&dir)
                    .arg(folder),
            )
            .unwrap();
        };
        let base = format!("file://{}", dir.display());
        let publish = |sha: &str, a: &str, b: &str| {
            let list = format!(
                "return {{\n  a = {{\n    install_info = {{\n      revision = '{a}',\n      url = '{base}/ga',\n    }},\n    tier = 1,\n  }},\n  b = {{\n    install_info = {{\n      generate = true,\n      location = 'in/b',\n      revision = '{b}',\n      url = '{base}/gb',\n    }},\n  }},\n}}\n"
            );
            write("latest", &format!("{{\"sha\": \"{sha}\"}}"));
            write(&format!("{sha}.lua"), &list);
            write(
                &format!("{sha}.json"),
                "{\"tree\": [{\"path\": \"a\", \"sha\": \"0\"}, {\"path\": \"a/highlights.scm\", \"sha\": \"1\"}, {\"path\": \"a/indents.scm\", \"sha\": \"2\"}]}",
            );
            write("nvim/lua/nvim-treesitter/parsers.lua", &list);
            pack("nvim", &format!("{sha}.tar.gz"));
        };
        write(
            "nvim/runtime/queries/a/highlights.scm",
            "; inherits: base,(more)\n(x) @a\n",
        );
        write("nvim/runtime/queries/base/highlights.scm", "(y) @b\n");
        write("nvim/runtime/queries/more/folds.scm", "(y) @b\n");
        write("nvim/runtime/queries/other/folds.scm", "");
        write("ga/src/parser.c", &PARSER.replace("VALUE", "1"));
        pack("ga", "ga/archive/r1.tar.gz");
        write("ga/src/parser.c", "nonsense");
        pack("ga", "ga/archive/r2.tar.gz");
        write("gb/in/b/grammar.js", "");
        pack("gb", "gb/archive/r1.tar.gz");
        // Stands in for both programs: one writes a parser, the other refuses what the file `bad` names.
        write(
            "tool",
            &format!(
                "#!/bin/sh\nif [ \"$1\" = generate ]; then mkdir -p src; echo '{}' > src/parser.c; else ! grep -q \"^$3$\" {}/bad || {{ echo refused >&2; exit 1; }}; fi\n",
                PARSER.trim().replace("VALUE", "2"),
                dir.display()
            ),
        );
        write("bad", "");
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(dir.join("tool"), fs::Permissions::from_mode(0o755)).unwrap();
        }
        let tool = dir.join("tool").display().to_string();
        let source = |v: &str| Source::Grammars {
            version: v.into(),
            archive: format!("{base}/*.tar.gz"),
            languages: "a,b".into(),
            generator: tool.clone(),
            checker: tool.clone(),
        };
        let out = dir.join("out");
        let path = "/usr/bin:/bin";
        let read = |p: &str| fs::read_to_string(out.join(p)).unwrap_or_default();
        publish("s1", "r1", "r1");
        let v = versions(
            &format!("{base}/latest"),
            &format!("{base}/*.lua"),
            &format!("{base}/*.json"),
            &["a", "b", "c"],
        )
        .unwrap();
        assert_eq!(
            v,
            serde_json::json!({ "version": "s1", "pins": { "a": { "source": format!("{base}/ga r1 ."), "generate": false }, "b": { "source": format!("{base}/gb r1 in/b"), "generate": true } }, "files": { "a/highlights.scm": "1" } })
        );
        let mut most = 0.0f64;
        run(&source("s1"), &out, path, &mut |p| {
            assert!(p >= most);
            most = p
        })
        .unwrap();
        assert!(most > 0.99);
        assert!(read("v-s1/queries/a/highlights.scm").contains("(x) @a"));
        assert_eq!(read("v-s1/queries/base/highlights.scm"), "(y) @b\n");
        assert!(out.join("v-s1/queries/more/folds.scm").is_file());
        assert!(!out.join("v-s1/queries/other").exists());
        assert!(out.join("v-s1/b/parser.dylib").is_file());
        assert_eq!(read("v-s1/a/source"), format!("{base}/ga r1 ."));
        assert!(!out.join("v-s1/work").exists());
        // What does not compile, fails its check or has no safe version changes nothing.
        publish("s2", "r2", "r1");
        assert!(run(&source("s2"), &out, path, &mut |_| {}).is_err());
        write("bad", "b\n");
        publish("s3", "r1", "r1");
        assert_eq!(run(&source("s3"), &out, path, &mut |_| {}).unwrap_err(), "refused");
        assert!(run(&source("../s1"), &out, path, &mut |_| {}).is_err());
        assert!(read("installed.json").contains("v-s1"));
        assert_eq!(fs::read_dir(&out).unwrap().count(), 2);
        // Only the queries changed, so nothing is downloaded or compiled for them.
        write("bad", "");
        fs::remove_dir_all(dir.join("gb")).unwrap();
        fs::remove_dir_all(dir.join("ga")).unwrap();
        write("nvim/runtime/queries/a/highlights.scm", "(z) @a\n");
        publish("s4", "r1", "r1");
        run(&source("s4"), &out, path, &mut |_| {}).unwrap();
        assert_eq!(read("v-s4/queries/a/highlights.scm"), "(z) @a\n");
        assert!(out.join("v-s4/b/parser.dylib").is_file());
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn pins() {
        let entry = |url: &str, rev: &str, loc: &str| {
            format!(
                "return {{\n  c3 = {{\n    url = 'https://github.com/x/c3',\n  }},\n  c = {{\n    install_info = {{\n      location = '{loc}',\n      revision = '{rev}',\n      url = '{url}',\n    }},\n    tier = 2,\n  }},\n}}\n"
            )
        };
        assert_eq!(
            pin(&entry("https://github.com/x/c", "v1.0", "in"), "c", false).unwrap(),
            Pin {
                url: "https://github.com/x/c".into(),
                revision: "v1.0".into(),
                location: "in".into(),
                generate: false
            }
        );
        for (u, r, l) in [
            ("http://github.com/x/c", "v1", "."),
            ("file:///x/c", "v1", "."),
            ("https://evil.example/x/c", "v1", "."),
            ("https://github.com/x/c", "../v1", "."),
            ("https://github.com/x/c", "v1", "/etc"),
            ("https://github.com/x/c", "-o", "."),
            ("https://github.com/x/../c", "v1", "."),
        ] {
            assert!(pin(&entry(u, r, l), "c", false).is_err(), "{u} {r} {l}")
        }
        assert!(pin(&entry("https://github.com/x/c", "v1", "."), "d", false).is_err());
    }
}
