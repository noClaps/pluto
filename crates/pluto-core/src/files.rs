use std::{collections::HashMap, path::Path, sync::mpsc};

use globset::{GlobBuilder, GlobSet, GlobSetBuilder};
use ignore::{WalkBuilder, WalkState};
use nucleo_matcher::{
    Config, Matcher, Utf32Str,
    pattern::{CaseMatching, Normalization, Pattern},
};
use serde::Serialize;

/// Hidden files count, ignored files do not.
pub fn walker(root: &Path) -> WalkBuilder {
    let mut walk = WalkBuilder::new(root);
    walk.hidden(false)
        .require_git(false)
        .filter_entry(|e| e.file_name() != ".git" && e.file_name() != ".DS_Store");
    walk
}

/// `folders` are those that are not ignored, empty ones and links included.
pub struct Files {
    pub paths: Vec<String>,
    pub folders: Vec<String>,
}

#[derive(Serialize, Debug, PartialEq)]
pub struct Found {
    pub path: String,
    pub hits: Vec<u32>,
}

impl Files {
    pub fn scan(root: &Path) -> Self {
        let (send, receive) = mpsc::channel();
        walker(root).build_parallel().run(|| {
            let send = send.clone();
            Box::new(move |entry| {
                if let Ok(entry) = entry
                    && let Some(kind) = entry.file_type()
                    && let Some(path) = entry.path().strip_prefix(root).ok().and_then(Path::to_str)
                    && !path.is_empty()
                {
                    // A link to a folder is not a file either.
                    let folder = kind.is_dir() || (kind.is_symlink() && entry.path().is_dir());
                    let _ = send.send((folder, path.to_owned()));
                }
                WalkState::Continue
            })
        });
        drop(send);
        let (mut paths, mut folders) = (vec![], vec![]);
        for (folder, path) in receive {
            if folder { folders.push(path) } else { paths.push(path) }
        }
        paths.sort();
        Self { paths, folders }
    }

    pub fn find(&self, query: &str, recent: &[String], limit: usize) -> Vec<Found> {
        let rank: HashMap<&str, u32> = recent.iter().enumerate().map(|(i, p)| (p.as_str(), i as u32)).collect();
        let last = u32::MAX;
        let query: String = query.split_whitespace().collect::<Vec<_>>().join(" ");
        if query.is_empty() {
            let mut paths: Vec<_> = self.paths.iter().collect();
            paths.sort_by_key(|p| (rank.get(p.as_str()).copied().unwrap_or(last), p.matches('/').count()));
            return paths
                .into_iter()
                .take(limit)
                .map(|p| Found {
                    path: p.clone(),
                    hits: vec![],
                })
                .collect();
        }
        let mut matcher = Matcher::new(Config::DEFAULT.match_paths());
        let pattern = Pattern::parse(&query, CaseMatching::Smart, Normalization::Smart);
        let mut buffer = Vec::new();
        let mut scored: Vec<(u32, &String)> = self
            .paths
            .iter()
            .filter_map(|path| {
                let mut score = pattern.score(Utf32Str::new(path, &mut buffer), &mut matcher)? * 4;
                // A match inside the file's own name beats one spread over its folders.
                let name = path.rsplit('/').next().unwrap_or(path);
                if let Some(inner) = pattern.score(Utf32Str::new(name, &mut buffer), &mut matcher) {
                    score += inner * 2
                }
                if let Some(age) = rank.get(path.as_str()) {
                    score += 40u32.saturating_sub(*age * 4)
                }
                Some((score, path))
            })
            .collect();
        scored.sort_by(|a, b| b.0.cmp(&a.0).then(a.1.len().cmp(&b.1.len())).then(a.1.cmp(b.1)));
        scored
            .into_iter()
            .take(limit)
            .map(|(_, path)| {
                let mut hits = Vec::new();
                pattern.indices(Utf32Str::new(path, &mut buffer), &mut matcher, &mut hits);
                hits.sort_unstable();
                hits.dedup();
                Found {
                    path: path.clone(),
                    hits,
                }
            })
            .collect()
    }
}

/// Patterns as language servers write them. Relative ones may match anywhere, and those that make no sense nothing.
pub fn globs(patterns: &[String]) -> GlobSet {
    let mut all = GlobSetBuilder::new();
    for p in patterns {
        let whole = if p.starts_with('/') { p.clone() } else { format!("**/{p}") };
        if let Ok(glob) = GlobBuilder::new(&whole).literal_separator(true).empty_alternates(true).build() {
            all.add(glob);
        }
    }
    all.build().unwrap_or_default()
}
