use gix_imara_diff::{Algorithm, Diff, InternedInput};
use serde::Serialize;

#[derive(Serialize, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Hunk {
    pub start: u32,
    pub count: u32,
    pub old_start: u32,
    pub old_count: u32,
}

pub fn diff(before: &str, after: &str) -> Vec<Hunk> {
    let input = InternedInput::new(before, after);
    let mut diff = Diff::compute(Algorithm::Histogram, &input);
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
