//! Compiles grammars on this Mac, from the sources and queries that Pluto's list of languages names.
use crate::install::{curl, io, run_tool};
use std::collections::BTreeMap;
use std::fs;
use std::path::Path;
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant};

/// One grammar, as its entry in the list describes it.
#[derive(serde::Serialize, serde::Deserialize, Clone)]
pub struct Part {
    id: String,
    url: String,
    revision: String,
    folder: String,
    /// For each kind, addresses and lines of queries in the order they belong.
    queries: BTreeMap<String, Vec<String>>,
    example: String,
}
impl Part {
    fn repository(&self) -> String {
        format!("{} {}", self.url, self.revision)
    }
    /// Everything that decides what is compiled.
    fn source(&self) -> String {
        format!("{} {}", self.repository(), self.folder)
    }
    /// The list was checked when it was read. This holds even if that ever misses something.
    fn is_safe(&self) -> bool {
        let inside = |s: &str| {
            !s.is_empty()
                && !s.starts_with(['-', '/'])
                && !s.split('/').any(|p| p == "..")
                && s.chars().all(|c| c.is_ascii_alphanumeric() || "._-/".contains(c))
        };
        let address = self
            .url
            .strip_prefix("https://")
            .or_else(|| self.url.strip_prefix("file:///"));
        address.is_some_and(inside)
            && [&self.id, &self.revision, &self.folder].into_iter().all(|s| inside(s))
            && self.queries.keys().all(|s| inside(s))
    }
}
/// What Pluto's own part of the work needs.
pub struct Tools<'a> {
    pub generator: &'a str,
    pub checker: &'a str,
    pub compare: bool,
    pub path: &'a str,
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
pub fn is_version(s: &str) -> bool {
    !s.is_empty() && s.chars().all(|c| c.is_ascii_alphanumeric())
}
/// The function that returns the grammar, which its generated parser declares once.
fn function(parser: &str) -> Option<&str> {
    let start = parser.find("TSLanguage *tree_sitter_")? + "TSLanguage *".len();
    let name = &parser[start..];
    let end = name.find(|c: char| !c.is_ascii_alphanumeric() && c != '_')?;
    name[end..].starts_with('(').then_some(&name[..end])
}
fn is_address(s: &str) -> bool {
    (s.starts_with("https://") || s.starts_with("file:///")) && !s.contains(char::is_whitespace)
}
/// Pluto knows this answer, and asks whether to install the program.
const NEEDS_GENERATOR: &str = "The tree-sitter program is missing.";
/// Downloads the queries of all parts at once, and writes one file for each kind.
fn queries(parts: &[Part], new: &Path, work: &Path) -> Result<(), String> {
    let mut all: Vec<&String> = parts
        .iter()
        .flat_map(|p| p.queries.values().flatten())
        .filter(|s| is_address(s))
        .collect();
    all.sort();
    all.dedup();
    let file = |a: &String| all.binary_search(&a).ok().map(|i| work.join(format!("{i}.scm")));
    if !all.is_empty() {
        // Not with curl's own retries: together with these it can report success for a download that failed.
        let mut c = curl();
        c.args(["--parallel", "--fail-early"]);
        for a in &all {
            c.arg("-o").arg(file(a).unwrap()).arg(a);
        }
        run_tool(&mut c).or_else(|_| run_tool(&mut c))?;
    }
    for p in parts {
        let to = new.join(&p.id);
        fs::create_dir_all(&to).map_err(io)?;
        for (kind, lines) in &p.queries {
            let mut text = String::new();
            for l in lines {
                match file(l) {
                    Some(f) => text += &fs::read_to_string(f).map_err(io)?,
                    None => text += l,
                }
                text.push('\n');
            }
            fs::write(to.join(format!("{kind}.scm")), text).map_err(io)?;
        }
    }
    Ok(())
}

/// Fills `new` with a folder for each part of a language. If one can't be built or fails its check, none is used, since they belong
/// together.
pub fn build(
    parts: &[Part],
    old: Option<&Path>,
    new: &Path,
    tools: &Tools,
    progress: &mut dyn FnMut(f64),
) -> Result<(), String> {
    if parts.is_empty() || !parts.iter().all(Part::is_safe) {
        return Err("The list of languages has an unexpected entry.".into());
    }
    run_tool(Command::new("/usr/bin/xcode-select").arg("-p"))
        .map_err(|_| "Compiling needs Apple’s command line tools. Install them with “xcode-select --install”.")?;
    let work = new.join("work");
    fs::create_dir_all(&work).map_err(io)?;
    queries(parts, new, &work)?;
    progress(0.1);
    for (i, p) in parts.iter().enumerate() {
        let to = new.join(&p.id);
        let library = to.join("parser.dylib");
        let name;
        // When only its queries changed, it is not compiled again.
        let same = old.map(|o| o.join(&p.id)).filter(|f| {
            fs::read_to_string(f.join("source")).is_ok_and(|s| s == p.source()) && f.join("parser.dylib").is_file()
        });
        if let Some(f) = same {
            fs::copy(f.join("parser.dylib"), &library).map_err(io)?;
            let old: serde_json::Value =
                serde_json::from_slice(&fs::read(f.join("part.json")).map_err(io)?).map_err(|e| e.to_string())?;
            name = old["function"].as_str().unwrap_or_default().to_string();
        } else {
            let place = work.join(
                p.repository()
                    .chars()
                    .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
                    .collect::<String>(),
            );
            if !place.is_dir() {
                unpack(&format!("{}/archive/{}.tar.gz", p.url, p.revision), &place)?;
            }
            progress(0.1 + 0.9 * (i as f64 + 0.4) / parts.len() as f64);
            let from = place.join(&p.folder);
            let src = from.join("src");
            if !src.join("parser.c").is_file() {
                if tools.generator.is_empty() {
                    return Err(NEEDS_GENERATOR.into());
                }
                limited(
                    Command::new(tools.generator)
                        .args(["generate", "--js-runtime", "native"])
                        .current_dir(&from)
                        .env("PATH", tools.path),
                    600,
                )?;
            }
            let parser = fs::read(src.join("parser.c")).map_err(|_| "Its source has no src/parser.c.")?;
            name = function(&String::from_utf8_lossy(&parser))
                .ok_or("Its src/parser.c does not say which function returns the grammar.")?
                .to_string();
            // Each file by itself, since a scanner can be C++ and a parser is always C.
            let mut link = Command::new("/usr/bin/xcrun");
            link.args(["clang++", "-dynamiclib", "-o"])
                .arg(&library)
                .env("PATH", tools.path);
            for (file, compiler, standard) in [
                ("parser.c", "clang", "-std=gnu11"),
                ("scanner.c", "clang", "-std=gnu11"),
                ("scanner.cc", "clang++", "-std=gnu++17"),
                ("scanner.cpp", "clang++", "-std=gnu++17"),
            ] {
                if !src.join(file).is_file() {
                    continue;
                }
                let object = from.join(format!("{file}.o"));
                let mut c = Command::new("/usr/bin/xcrun");
                c.args([compiler, "-O2", "-w", standard, "-c", "-I"])
                    .arg(&src)
                    .arg("-o")
                    .arg(&object)
                    .arg(src.join(file))
                    .env("PATH", tools.path);
                limited(&mut c, 600)?;
                link.arg(object);
            }
            limited(&mut link, 60)?;
        }
        fs::write(to.join("source"), p.source()).map_err(io)?;
        let about = serde_json::json!({ "function": name, "example": p.example });
        fs::write(to.join("part.json"), about.to_string()).map_err(io)?;
        let mut c = Command::new(tools.checker);
        c.arg("--check-grammar").arg(new).arg(&p.id);
        if tools.compare
            && let Some(o) = old
        {
            c.arg(o);
        }
        limited(&mut c, 60)?;
        progress(0.1 + 0.9 * (i as f64 + 1.0) / parts.len() as f64);
    }
    fs::remove_dir_all(work).map_err(io)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::install::{Source, run};
    const PARSER: &str = "typedef int TSLanguage;\nvoid *tree_sitter_a_external_scanner_create(void);\nconst TSLanguage *tree_sitter_a(void) { return (void *)VALUE; }\n";
    fn part(id: &str, url: &str, revision: &str) -> Part {
        Part {
            id: id.into(),
            url: url.into(),
            revision: revision.into(),
            folder: ".".into(),
            queries: BTreeMap::new(),
            example: "x".into(),
        }
    }
    /// Two grammars that belong together, served from disk.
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
        write("q/base.scm", "(y) @b\n");
        write("q/a.scm", "(x) @a");
        write("ga/src/parser.c", &PARSER.replace("VALUE", "1"));
        write(
            "ga/src/scanner.cc",
            "#include <string>\nextern \"C\" void *tree_sitter_a_external_scanner_create() { return new std::string(\"a\"); }\n",
        );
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
        let source = |version: &str, revision: &str, query: &str| {
            let mut a = part("a", &format!("{base}/ga"), revision);
            a.queries.insert(
                "highlights".into(),
                vec![format!("{base}/q/base.scm"), format!("{base}/q/{query}.scm")],
            );
            a.queries.insert(
                "symbols".into(),
                vec!["; https://a.b in a line".into(), "(z) @c".into()],
            );
            let mut b = part("b", &format!("{base}/gb"), "r1");
            b.folder = "in/b".into();
            Source::Grammars {
                version: version.into(),
                parts: vec![a, b],
                compare: true,
                generator: tool.clone(),
                checker: tool.clone(),
            }
        };
        let out = dir.join("out");
        let path = "/usr/bin:/bin";
        let read = |p: &str| fs::read_to_string(out.join(p)).unwrap_or_default();
        let mut most = 0.0f64;
        run(&source("s1", "r1", "a"), &out, path, &mut |p| {
            assert!(p >= most);
            most = p
        })
        .unwrap();
        assert!(most > 0.99);
        assert_eq!(read("v-s1/a/highlights.scm"), "(y) @b\n\n(x) @a\n");
        assert_eq!(read("v-s1/a/symbols.scm"), "; https://a.b in a line\n(z) @c\n");
        assert!(out.join("v-s1/b/parser.dylib").is_file());
        assert!(read("v-s1/a/source").starts_with(&format!("{base}/ga r1 .")));
        assert!(read("v-s1/a/part.json").contains("\"tree_sitter_a\""));
        assert!(read("v-s1/b/part.json").contains("\"tree_sitter_a\""));
        assert!(!out.join("v-s1/work").exists());
        // One without a parser needs the program that makes it.
        let mut without = source("s2", "r1", "a");
        if let Source::Grammars { generator, .. } = &mut without {
            generator.clear();
        }
        fs::remove_file(out.join("v-s1/b/source")).unwrap();
        assert_eq!(run(&without, &out, path, &mut |_| {}).unwrap_err(), NEEDS_GENERATOR);
        // What does not compile, fails its check, is not there or has no safe version changes nothing.
        assert!(run(&source("s2", "r2", "a"), &out, path, &mut |_| {}).is_err());
        let gone = run(&source("s2", "r1", "gone"), &out, path, &mut |_| {}).unwrap_err();
        assert!(gone.contains("gone.scm"), "{gone}");
        write("bad", "b\n");
        assert_eq!(
            run(&source("s3", "r1", "a"), &out, path, &mut |_| {}).unwrap_err(),
            "refused"
        );
        assert!(run(&source("../s1", "r1", "a"), &out, path, &mut |_| {}).is_err());
        assert!(read("installed.json").contains("v-s1"));
        assert_eq!(fs::read_dir(&out).unwrap().count(), 2);
        // Only the queries changed, so nothing is compiled for them.
        write("bad", "");
        run(&source("s3", "r1", "a"), &out, path, &mut |_| {}).unwrap();
        fs::remove_dir_all(dir.join("gb")).unwrap();
        fs::remove_dir_all(dir.join("ga")).unwrap();
        write("q/new.scm", "(z) @a\n");
        run(&source("s4", "r1", "new"), &out, path, &mut |_| {}).unwrap();
        assert!(read("v-s4/a/part.json").contains("\"tree_sitter_a\""));
        assert!(read("v-s4/a/highlights.scm").contains("(z) @a"));
        assert!(out.join("v-s4/b/parser.dylib").is_file());
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn unsafe_parts() {
        let good = part("c", "https://github.com/x/c", "v1");
        assert!(good.is_safe());
        for change in [
            |p: &mut Part| p.url = "http://github.com/x/c".into(),
            |p: &mut Part| p.url = "https://github.com/x/../c".into(),
            |p: &mut Part| p.revision = "../v1".into(),
            |p: &mut Part| p.revision = "-o".into(),
            |p: &mut Part| p.folder = "/etc".into(),
            |p: &mut Part| p.id = "../c".into(),
            |p: &mut Part| drop(p.queries.insert("../x".into(), vec![])),
        ] {
            let mut p = good.clone();
            change(&mut p);
            assert!(!p.is_safe(), "{}", p.source())
        }
    }
}
