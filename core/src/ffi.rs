use std::ffi::{CStr, CString, c_char, c_void};
use std::path::Path;

use crate::{code, files::Files, git, install, markdown, search, server::Server};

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
unsafe extern "C" fn pluto_git_status(root: *const c_char) -> *mut c_char {
    git::status(Path::new(unsafe { text(root) })).map_or(std::ptr::null_mut(), |s| json(&s))
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_git_base(path: *const c_char) -> *mut c_char {
    git::base(Path::new(unsafe { text(path) })).map_or(std::ptr::null_mut(), give)
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_diff(before: *const c_char, after: *const c_char) -> *mut c_char {
    json(&git::diff(unsafe { text(before) }, unsafe { text(after) }))
}

type Event = extern "C" fn(*mut c_void, *const c_char);
// The caller promises that `event` may be called from another thread.
unsafe impl Send for Context {}

/// Starts a language server. `event` gets each message, then NULL once when the server has gone.
#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_server_start(
    command: *const c_char,
    event: Event,
    context: *mut c_void,
    error: *mut *mut c_char,
) -> *mut Server {
    let context = Context(context);
    let started = serde_json::from_str(unsafe { text(command) })
        .map_err(|e| e.to_string())
        .and_then(|c| {
            Server::start(c, move |message| {
                let context = &context;
                match message {
                    Some(m) => {
                        if let Ok(m) = CString::new(m) {
                            event(context.0, m.as_ptr())
                        }
                    }
                    None => event(context.0, std::ptr::null()),
                }
            })
        });
    match started {
        Ok(server) => Box::into_raw(Box::new(server)),
        Err(e) => {
            unsafe { *error = give(e) };
            std::ptr::null_mut()
        }
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_server_send(server: *const Server, message: *const c_char) {
    unsafe { (*server).send(CStr::from_ptr(message).to_bytes().to_vec()) }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_server_free(server: *mut Server) {
    if !server.is_null() {
        drop(unsafe { Box::from_raw(server) })
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_install(
    source: *const c_char,
    folder: *const c_char,
    path: *const c_char,
    progress: extern "C" fn(*mut c_void, f64),
    context: *mut c_void,
) -> *mut c_char {
    let result = serde_json::from_str(unsafe { text(source) })
        .map_err(|e| e.to_string())
        .and_then(|s| {
            install::run(
                &s,
                Path::new(unsafe { text(folder) }),
                unsafe { text(path) },
                &mut |p| progress(context, p),
            )
        });
    result.err().map_or(std::ptr::null_mut(), give)
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_grammar_versions(
    latest: *const c_char,
    list: *const c_char,
    tree: *const c_char,
    languages: *const c_char,
) -> *mut c_char {
    let languages: Vec<&str> = unsafe { text(languages) }.split(',').collect();
    json(
        &crate::grammars::versions(
            unsafe { text(latest) },
            unsafe { text(list) },
            unsafe { text(tree) },
            &languages,
        )
        .unwrap_or_else(|e| serde_json::json!({ "error": e })),
    )
}

#[unsafe(no_mangle)]
unsafe extern "C" fn pluto_markdown(source: *const c_char) -> *mut c_char {
    json(&markdown::render(unsafe { text(source) }))
}
