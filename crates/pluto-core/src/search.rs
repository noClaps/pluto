use std::{collections::HashMap, path::Path};

use grep_matcher::Matcher;
use grep_regex::{RegexMatcher, RegexMatcherBuilder};
use grep_searcher::{BinaryDetection, Searcher, SearcherBuilder, sinks::Lossy};
use ignore::{WalkState, overrides::OverrideBuilder};
use serde::{Deserialize, Serialize};

use crate::{
    code::{self, Finder},
    files::walker,
};

#[derive(Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
pub struct Request {
    /// "text", "regex", "symbol" or "pattern".
    pub mode: String,
    pub query: String,
    pub case_sensitive: bool,
    pub word: bool,
    /// For symbols: "function", "type", "variable" or "" for any, and "definitions", "uses" or "" for both.
    pub kind: String,
    pub scope: String,
    /// For patterns: also work out what each match would become. May use `$A`.
    pub replacement: Option<String>,
    /// Comma-separated globs.
    pub include: String,
    pub exclude: String,
    /// Files with unsaved edits, by relative path, searched as they are in the editor.
    pub unsaved: HashMap<String, String>,
}

#[derive(Serialize, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct Match {
    pub line: u64,
    pub start: usize,
    pub end: usize,
    /// Only when a match ends on a later line.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub end_line: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub replacement: Option<String>,
}
#[derive(Serialize, Debug, PartialEq)]
pub struct FileMatches {
    pub path: String,
    pub matches: Vec<Match>,
}

fn matches(searcher: &mut Searcher, matcher: &RegexMatcher, path: &Path, unsaved: Option<&String>) -> Vec<Match> {
    let mut out = Vec::new();
    let sink = Lossy(|number, line: &str| {
        // Counts UTF-16 units as it goes, so long lines stay linear.
        // Without its line break, so `$` finds the end.
        let line = line.trim_end_matches(['\n', '\r']);
        let (mut byte, mut unit) = (0, 0);
        let mut column = |to: usize| {
            unit += line[byte..to].encode_utf16().count();
            byte = to;
            unit
        };
        let _ = matcher.find_iter(line.as_bytes(), |m| {
            if !m.is_empty() && line.is_char_boundary(m.start()) && line.is_char_boundary(m.end()) {
                let start = column(m.start());
                out.push(Match {
                    line: number - 1,
                    start,
                    end: column(m.end()),
                    ..Default::default()
                });
            }
            true
        });
        Ok(true)
    });
    let _ = match unsaved {
        Some(text) => searcher.search_slice(matcher, text.as_bytes(), sink),
        None => searcher.search_path(matcher, path, sink),
    };
    out
}

impl Request {
    fn is_code(&self) -> bool {
        matches!(self.mode.as_str(), "symbol" | "pattern")
    }
}
fn matcher(request: &Request) -> Result<RegexMatcher, String> {
    let regex = request.mode == "regex";
    RegexMatcherBuilder::new()
        .case_insensitive(!request.case_sensitive)
        .word(request.word)
        .fixed_strings(!regex)
        .multi_line(true)
        .line_terminator(Some(b'\n'))
        .build(&request.query)
        .map_err(|e| e.to_string())
}
/// Symbol and Pattern matches within one text.
pub fn within(text: &str, language: &str, request: &Request) -> Result<Vec<Match>, String> {
    if request.query.is_empty() {
        return Ok(vec![]);
    }
    let Some(lang) = code::named(language) else {
        return Ok(vec![]);
    };
    let matcher = matcher(request)?;
    Ok(Finder::new(request, &matcher, Some(&lang))?.find(text, &lang))
}

pub fn run(root: &Path, request: &Request, found: &(dyn Fn(FileMatches) -> bool + Sync)) -> Result<(), String> {
    if request.query.is_empty() {
        return Ok(());
    }
    let matcher = matcher(request)?;
    let code = if request.is_code() {
        Some(Finder::new(request, &matcher, None)?)
    } else {
        None
    };
    let mut globs = OverrideBuilder::new(root);
    for (list, sign) in [(&request.include, ""), (&request.exclude, "!")] {
        for glob in list.split(',').map(str::trim).filter(|g| !g.is_empty()) {
            // A bare folder name means everything in it.
            let glob = glob.trim_end_matches('/');
            globs.add(&format!("{sign}{glob}")).map_err(|e| e.to_string())?;
            if !glob.contains(['*', '.']) {
                globs.add(&format!("{sign}{glob}/**")).map_err(|e| e.to_string())?;
            }
        }
    }
    let mut walk = walker(root);
    walk.overrides(globs.build().map_err(|e| e.to_string())?);
    walk.build_parallel().run(|| {
        let mut searcher = SearcherBuilder::new()
            .binary_detection(BinaryDetection::quit(0))
            .line_number(true)
            .build();
        let (matcher, code) = (matcher.clone(), &code);
        Box::new(move |entry| {
            let Ok(entry) = entry else { return WalkState::Continue };
            if !entry.file_type().is_some_and(|t| t.is_file()) {
                return WalkState::Continue;
            }
            let Some(path) = entry.path().strip_prefix(root).ok().and_then(Path::to_str) else {
                return WalkState::Continue;
            };
            let unsaved = request.unsaved.get(path);
            let matches = match code {
                Some(finder) => (|| {
                    let lang = code::of(entry.path()).or_else(|| code::by_interpreter(entry.path()))?;
                    // Above 10 MB files are plain text only.
                    let text = match unsaved {
                        Some(t) => t.clone(),
                        None if entry.metadata().ok()?.len() > 10_000_000 => return None,
                        None => std::fs::read_to_string(entry.path()).ok()?,
                    };
                    Some(finder.find(&text, &lang))
                })()
                .unwrap_or_default(),
                None => matches(&mut searcher, &matcher, entry.path(), unsaved),
            };
            if matches.is_empty()
                || found(FileMatches {
                    path: path.to_owned(),
                    matches,
                })
            {
                WalkState::Continue
            } else {
                WalkState::Quit
            }
        })
    });
    Ok(())
}
