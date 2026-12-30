#pragma once
#include <stdbool.h>
#include <stddef.h>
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
/// Text or an attribute's value from HTML with its entities replaced, as plain text.
char *pluto_unescape(const char *html, bool attribute);
/// Calls `found` once per matching file with {"path", "matches": [{"line", "start", "end", "endLine"?, "replacement"?}]}, from several threads.
/// Lines count from 0 and columns are UTF-16. Return false to stop. The result is NULL or an error message.
char *pluto_search(const char *root, const char *request, bool (*found)(void *, const char *), void *context);
/// The program that a file's first line says to run it with.
char *pluto_interpreter(const char *line);
/// Tells the core about a language, so files with these extensions or names (comma-separated) can be searched by meaning.
void pluto_add_language(const char *id, const char *names, const void *grammar);
/// Symbol and Pattern matches in one text: {"matches": [...], "error": string | null}
char *pluto_search_text(const char *text, size_t length, const char *language, const char *request);
/// Changed line ranges: [{"start", "count", "oldStart", "oldCount"}]
char *pluto_diff(const char *before, size_t before_length, const char *after, size_t after_length);
