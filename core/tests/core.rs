use pluto_core::{
    files::Files,
    git,
    search::{self, FileMatches, Match, Request},
};
use std::{
    fs,
    path::{Path, PathBuf},
    process::Command,
    sync::Mutex,
};

struct Temp(PathBuf);
impl Drop for Temp {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}
fn project(name: &str, files: &[(&str, &str)]) -> Temp {
    let root = std::env::temp_dir().join(format!("pluto-test-{name}-{}", std::process::id()));
    for (path, text) in files {
        let p = root.join(path);
        fs::create_dir_all(p.parent().unwrap()).unwrap();
        fs::write(p, text).unwrap();
    }
    Temp(root)
}
fn search(root: &Path, r: Request) -> Vec<FileMatches> {
    let out = Mutex::new(vec![]);
    search::run(root, &r, &|f| {
        out.lock().unwrap().push(f);
        true
    })
    .unwrap();
    let mut out = out.into_inner().unwrap();
    out.sort_by(|a, b| a.path.cmp(&b.path));
    out
}
fn paths(v: &[FileMatches]) -> Vec<&str> {
    v.iter().map(|f| f.path.as_str()).collect()
}

#[test]
fn finds_files() {
    let t = project(
        "files",
        &[
            ("src/lexer.rs", ""),
            ("src/parser/mod.rs", ""),
            ("docs/lexical.md", ""),
            ("target/lexer.o", ""),
            ("half/target/x", ""),
            (".github/a.yml", ""),
            (".gitignore", "target\n"),
            (".git/config", ""),
        ],
    );
    let f = Files::scan(&t.0);
    let mut folders = f.folders.clone();
    folders.sort();
    assert_eq!(folders, [".github", "docs", "half", "src", "src/parser"]);
    assert_eq!(
        f.paths,
        [
            ".github/a.yml",
            ".gitignore",
            "docs/lexical.md",
            "src/lexer.rs",
            "src/parser/mod.rs"
        ]
    );
    assert_eq!(f.find("lexer", &[], 5)[0].path, "src/lexer.rs");
    assert_eq!(f.find("lexer", &[], 5)[0].hits, [4, 5, 6, 7, 8]);
    assert_eq!(f.find("par mod", &[], 5)[0].path, "src/parser/mod.rs");
    assert_eq!(
        f.find("", &["src/parser/mod.rs".into()], 2)[0].path,
        "src/parser/mod.rs"
    );
    assert!(f.find("zzz", &[], 5).is_empty());
}
#[test]
fn searches() {
    let t = project(
        "search",
        &[
            ("a.rs", "let foo = 1;\nfoobar(Foo);\n"),
            ("b.md", "é😀 foo\n"),
            ("sub/c.rs", "foo\n"),
            ("bin", "foo\0"),
            ("out/x.rs", "foo"),
            (".gitignore", "out\n"),
        ],
    );
    let q = || Request {
        query: "foo".into(),
        ..Default::default()
    };
    let r = search(&t.0, q());
    assert_eq!(paths(&r), ["a.rs", "b.md", "sub/c.rs"]);
    assert_eq!(
        r[0].matches,
        [
            Match {
                line: 0,
                start: 4,
                end: 7,
                ..Default::default()
            },
            Match {
                line: 1,
                start: 0,
                end: 3,
                ..Default::default()
            },
            Match {
                line: 1,
                start: 7,
                end: 10,
                ..Default::default()
            }
        ]
    );
    assert_eq!(
        r[1].matches,
        [Match {
            line: 0,
            start: 4,
            end: 7,
            ..Default::default()
        }],
        "columns are UTF-16"
    );
    assert_eq!(
        search(
            &t.0,
            Request {
                case_sensitive: true,
                word: true,
                ..q()
            }
        )[0]
        .matches
        .len(),
        1
    );
    assert_eq!(
        paths(&search(
            &t.0,
            Request {
                include: "*.rs".into(),
                ..q()
            }
        )),
        ["a.rs", "sub/c.rs"]
    );
    assert_eq!(
        paths(&search(
            &t.0,
            Request {
                exclude: "sub, *.md".into(),
                ..q()
            }
        )),
        ["a.rs"]
    );
    assert_eq!(
        paths(&search(
            &t.0,
            Request {
                include: "sub".into(),
                ..q()
            }
        )),
        ["sub/c.rs"]
    );
    assert_eq!(
        search(
            &t.0,
            Request {
                query: r"foo\w+".into(),
                mode: "regex".into(),
                ..Default::default()
            }
        )
        .len(),
        1
    );
    assert_eq!(
        search(
            &t.0,
            Request {
                query: "^foo$".into(),
                mode: "regex".into(),
                ..Default::default()
            }
        )
        .len(),
        1
    );
    assert_eq!(
        search(
            &t.0,
            Request {
                query: "foo(".into(),
                ..Default::default()
            }
        )
        .len(),
        0
    );
    assert!(
        search::run(
            &t.0,
            &Request {
                query: "foo(".into(),
                mode: "regex".into(),
                ..Default::default()
            },
            &|_| true
        )
        .is_err()
    );
    let unsaved = [("a.rs".to_string(), "nothing".to_string())].into();
    assert_eq!(paths(&search(&t.0, Request { unsaved, ..q() })), ["b.md", "sub/c.rs"]);
}
#[test]
fn compares_with_git() {
    let t = project(
        "git",
        &[
            ("a.txt", "1\n2\n3\n"),
            ("gone.txt", "x"),
            ("same.txt", "s"),
            (".gitignore", "ign\n"),
        ],
    );
    let run = |a: &[&str]| {
        assert!(
            Command::new("git")
                .args([
                    "-c",
                    "user.name=t",
                    "-c",
                    "user.email=t@t",
                    "-c",
                    "commit.gpgsign=false"
                ])
                .args(a)
                .current_dir(&t.0)
                .output()
                .unwrap()
                .status
                .success()
        )
    };
    run(&["init", "-q", "-b", "trunk"]);
    assert_eq!(
        git::status(&t.0).unwrap().branch,
        "trunk",
        "works before the first commit"
    );
    run(&["add", "."]);
    run(&["commit", "-qm", "x"]);
    fs::write(t.0.join("a.txt"), "1\nTWO\n3\n4\n").unwrap();
    fs::write(t.0.join("new.txt"), "").unwrap();
    fs::write(t.0.join("ign"), "").unwrap();
    fs::write(t.0.join("staged.txt"), "").unwrap();
    run(&["add", "staged.txt"]);
    fs::remove_file(t.0.join("gone.txt")).unwrap();
    let s = git::status(&t.0).unwrap();
    let files: Vec<_> = s.files.iter().map(|(k, v)| (k.as_str(), *v)).collect();
    assert_eq!(
        files,
        [("a.txt", 'M'), ("gone.txt", 'D'), ("new.txt", '?'), ("staged.txt", 'A')]
    );
    let base = git::base(&t.0.join("a.txt")).unwrap();
    assert_eq!(base, "1\n2\n3\n");
    assert!(git::base(&t.0.join("new.txt")).is_none());
    let h = git::diff(&base, "1\nTWO\n3\n4\n");
    assert_eq!(
        h,
        [
            git::Hunk {
                start: 1,
                count: 1,
                old_start: 1,
                old_count: 1
            },
            git::Hunk {
                start: 3,
                count: 1,
                old_start: 3,
                old_count: 0
            }
        ]
    );
}
