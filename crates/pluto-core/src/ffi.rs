use std::ffi::{CStr, CString, c_char, c_void};
use std::path::Path;

use globset::GlobSet;

use crate::{
    code,
    files::{self, Files},
    search,
};

/// # Safety
/// `text` must be null or a valid C string that outlives the call.
unsafe fn text<'a>(text: *const c_char) -> &'a str {
    if text.is_null() {
        return "";
    }
    unsafe { CStr::from_ptr(text) }.to_str().unwrap_or("")
}

fn give(text: String) -> *mut c_char {
    CString::new(text.replace('\0', "")).map_or(std::ptr::null_mut(), CString::into_raw)
}

fn json(value: &impl serde::Serialize) -> *mut c_char {
    serde_json::to_string(value).map_or(std::ptr::null_mut(), give)
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_free(text: *mut c_char) {
    if !text.is_null() {
        drop(unsafe { CString::from_raw(text) })
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_files_scan(root: *const c_char) -> *mut Files {
    Box::into_raw(Box::new(Files::scan(Path::new(unsafe { text(root) }))))
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_files_free(files: *mut Files) {
    if !files.is_null() {
        drop(unsafe { Box::from_raw(files) })
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_files_count(files: *const Files) -> u32 {
    unsafe { &*files }.paths.len() as u32
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_files_folders(files: *const Files) -> *mut c_char {
    json(&unsafe { &*files }.folders)
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_files_find(
    files: *const Files,
    query: *const c_char,
    recent: *const c_char,
    limit: u32,
) -> *mut c_char {
    let recent: Vec<String> = serde_json::from_str(unsafe { text(recent) }).unwrap_or_default();
    json(&unsafe { &*files }.find(unsafe { text(query) }, &recent, limit as usize))
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_globs_new(patterns: *const c_char) -> *mut GlobSet {
    let patterns: Vec<String> = serde_json::from_str(unsafe { text(patterns) }).unwrap_or_default();
    Box::into_raw(Box::new(files::globs(&patterns)))
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_globs_match(globs: *const GlobSet, path: *const c_char) -> bool {
    unsafe { &*globs }.is_match(unsafe { text(path) })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_globs_free(globs: *mut GlobSet) {
    if !globs.is_null() {
        drop(unsafe { Box::from_raw(globs) })
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_unescape(html: *const c_char, attribute: bool) -> *mut c_char {
    let html = unsafe { text(html) };
    give(if attribute { htmlize::unescape_attribute(html) } else { htmlize::unescape(html) }.into_owned())
}

struct Context(*mut c_void);
// The caller promises that `found` may be called from several threads.
unsafe impl Sync for Context {}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_search(
    root: *const c_char,
    request: *const c_char,
    found: extern "C" fn(*mut c_void, *const c_char) -> bool,
    context: *mut c_void,
) -> *mut c_char {
    let request = match serde_json::from_str(unsafe { text(request) }) {
        Ok(request) => request,
        Err(error) => return give(error.to_string()),
    };
    let context = Context(context);
    let result = search::run(Path::new(unsafe { text(root) }), &request, &|file| {
        let context = &context;
        let Ok(line) = serde_json::to_string(&file)
            .map_err(drop)
            .and_then(|s| CString::new(s).map_err(drop))
        else {
            return true;
        };
        found(context.0, line.as_ptr())
    });
    result.err().map_or(std::ptr::null_mut(), give)
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_add_language(id: *const c_char, names: *const c_char, grammar: *const c_void) {
    unsafe { code::add(text(id), text(names), grammar) }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_interpreter(line: *const c_char) -> *mut c_char {
    code::interpreter(unsafe { text(line) }).map_or(std::ptr::null_mut(), |s| give(s.into()))
}

#[derive(serde::Serialize)]
struct Within {
    matches: Vec<search::Match>,
    error: Option<String>,
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_search_text(
    source: *const c_char,
    language: *const c_char,
    request: *const c_char,
) -> *mut c_char {
    let result = serde_json::from_str(unsafe { text(request) })
        .map_err(|e| e.to_string())
        .and_then(|r| search::within(unsafe { text(source) }, unsafe { text(language) }, &r));
    json(&match result {
        Ok(matches) => Within { matches, error: None },
        Err(error) => Within {
            matches: vec![],
            error: Some(error),
        },
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_diff(before: *const c_char, after: *const c_char) -> *mut c_char {
    json(&crate::diff::diff(unsafe { text(before) }, unsafe { text(after) }))
}
