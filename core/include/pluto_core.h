#pragma once
#include <stdbool.h>
#include <stdint.h>
// Every returned string is JSON owned by the caller and must be passed to pluto_free. NULL means nothing to report.
typedef struct PlutoFiles PlutoFiles;
void pluto_free(char *text);
PlutoFiles *pluto_files_scan(const char *root);
void pluto_files_free(PlutoFiles *files);
uint32_t pluto_files_count(const PlutoFiles *files);
/// The folders that are not ignored: [path]
char *pluto_files_folders(const PlutoFiles *files);
/// Best matches first: [{"path", "hits": [character index]}]. `recent` is a JSON array of paths that rank higher.
char *pluto_files_find(const PlutoFiles *files, const char *query, const char *recent, uint32_t limit);
/// Calls `found` once per matching file with {"path", "matches": [{"line", "start", "end", "endLine"?, "replacement"?}]}, from several threads.
/// Lines count from 0 and columns are UTF-16. Return false to stop. The result is NULL or an error message.
char *pluto_search(const char *root, const char *request, bool (*found)(void *, const char *), void *context);
/// Tells the core about a language, so files with these extensions or names (comma-separated) can be searched by meaning.
void pluto_add_language(const char *id, const char *names, const void *grammar);
/// Symbol and Pattern matches in one text: {"matches": [...], "error": string | null}
char *pluto_search_text(const char *text, const char *language, const char *request);
/// {"branch", "root", "files": {path: "M" | "A" | "D" | "?"}}
char *pluto_git_status(const char *root);
/// The file as it was in the last commit, as plain text.
char *pluto_git_base(const char *path);
/// Changed line ranges: [{"start", "count", "oldStart", "oldCount"}]
char *pluto_diff(const char *before, const char *after);
/// Starts {"program", "args", "folder", "path", "log"}. `event` gets each message from another thread, then NULL once when it has gone.
typedef struct PlutoServer PlutoServer;
PlutoServer *pluto_server_start(const char *command, void (*event)(void *, const char *), void *context, char **error);
/// Never blocks: a writer thread passes messages on.
void pluto_server_send(const PlutoServer *server, const char *message);
/// Closes the server's input and ends it if it is still running shortly afterwards. `event` may still be called until its NULL.
void pluto_server_free(PlutoServer *server);
/// Installs or updates a language server in `folder`, leaving "installed.json" there: {"version", "folder"}. Blocks. NULL or an error message.
char *pluto_install(const char *source, const char *folder, const char *path, void (*progress)(void *, double), void *context);
/// What Neovim's list of grammars has now, with * for its version in `list` and `tree`: {"version", "pins": {language: {"source", "generate"}}, "files": {path: hash}} or {"error"}. Blocks.
char *pluto_grammar_versions(const char *latest, const char *list, const char *tree, const char *languages);
/// GitHub's Markdown: {"html", "code": [{"language", "text"}], "captions": [{"position", "html"}]}
char *pluto_markdown(const char *text);
