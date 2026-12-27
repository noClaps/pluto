#pragma once
#include <stdint.h>

/// Writes a log to `path` when Pluto crashes: what went wrong, what led up to it and where it was.
/// `about` goes at the top. Nothing is written until then. Call it once, on the main thread.
void crash_log_start(const char *path, const char *about);

/// Remembers one step for the log. Only the last ones are kept, in memory. Any thread may call it.
/// `detail` may be null. The same step again is only counted, with its newest detail.
void crash_log_step(const char *step, const char *detail);

/// Remembers the exception that is about to end Pluto, for the log of that crash. Only the first one counts.
void crash_log_exception(const char *what, const uintptr_t *stack, int count);

/// Adds something that went wrong but did not end Pluto, along with the steps before it.
void crash_log_problem(const char *what, const uintptr_t *stack, int count);
