use std::{collections::BTreeMap, path::Path};

use gix::status::{Item, index_worktree::iter::Summary};
use serde::Serialize;

#[derive(Serialize, Debug)]
/// `git` is where the repository keeps itself, which for a worktree or a folder inside a repository is elsewhere.
pub struct Status {
    pub branch: String,
    pub root: String,
    pub git: Vec<String>,
    pub files: BTreeMap<String, char>,
}

pub fn status(root: &Path) -> Option<Status> {
    let repo = gix::discover(root).ok()?;
    let work = repo.workdir()?.canonicalize().ok()?;
    let branch = match repo.head_name().ok()? {
        Some(name) => name.shorten().to_string(),
        None => repo.head_id().ok()?.shorten_or_id().to_string(),
    };
    let mut files = BTreeMap::new();
    let items = repo
        .status(gix::progress::Discard)
        .ok()?
        .untracked_files(gix::status::UntrackedFiles::Files)
        .into_iter(None)
        .ok()?;
    for item in items.flatten() {
        let letter = match &item {
            Item::IndexWorktree(change) => match change.summary() {
                Some(Summary::Removed) => 'D',
                Some(Summary::Added) => '?',
                Some(_) => 'M',
                None => continue,
            },
            Item::TreeIndex(gix::diff::index::Change::Addition { .. }) => 'A',
            Item::TreeIndex(gix::diff::index::Change::Deletion { .. }) => 'D',
            Item::TreeIndex(_) => 'M',
        };
        let path = item.location().to_string();
        // Staged as new and then edited is still a new file.
        let old = files.get(&path).copied();
        files.insert(
            path,
            if old == Some('A') || (letter == 'A' && old.is_some()) {
                'A'
            } else {
                letter
            },
        );
    }
    let git = [repo.git_dir(), repo.common_dir()]
        .iter()
        .filter_map(|p| Some(p.canonicalize().ok()?.to_str()?.to_owned()))
        .collect();
    Some(Status {
        branch,
        root: work.to_str()?.to_owned(),
        git,
        files,
    })
}

pub fn base(path: &Path) -> Option<String> {
    let path = path.parent()?.canonicalize().ok()?.join(path.file_name()?);
    let repo = gix::discover(path.parent()?).ok()?;
    let relative = path.strip_prefix(repo.workdir()?.canonicalize().ok()?).ok()?.to_owned();
    let entry = repo.head_tree().ok()?.lookup_entry_by_path(relative).ok()??;
    let object = entry.object().ok()?;
    String::from_utf8(object.data.clone()).ok()
}

#[derive(Serialize, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Hunk {
    pub start: u32,
    pub count: u32,
    pub old_start: u32,
    pub old_count: u32,
}

pub fn diff(before: &str, after: &str) -> Vec<Hunk> {
    let input = gix::diff::blob::InternedInput::new(before, after);
    let mut diff = gix::diff::blob::Diff::compute(gix::diff::blob::Algorithm::Histogram, &input);
    diff.postprocess_lines(&input);
    diff.hunks()
        .map(|h| Hunk {
            start: h.after.start,
            count: h.after.end - h.after.start,
            old_start: h.before.start,
            old_count: h.before.end - h.before.start,
        })
        .collect()
}
