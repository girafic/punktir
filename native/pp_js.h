#pragma once

#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32)
#define PP_EXPORT __declspec(dllexport)
#else
#define PP_EXPORT __attribute__((visibility("default"), used))
#endif

#ifdef __cplusplus
extern "C" {
#endif

/// A JavaScript environment for a plugin, without network, files and windows.
/// What it can do to the outside goes through `host`.
typedef struct PpJs PpJs;

/// Call from JavaScript to the app. `args` is JSON, the answer too. It has to
/// come from `pp_js_alloc` and is freed here.
typedef char *(*PpJsHost)(int64_t id, const char *name, const char *args);

PP_EXPORT void *pp_js_alloc(size_t size);
PP_EXPORT void pp_js_free(void *memory);

/// Length of a text in bytes.
PP_EXPORT size_t pp_js_length(const char *text);

/// `prelude` is an expression whose value is a function. It gets the access to
/// the app and returns the function that `pp_js_send` calls. `NULL` if that
/// fails, `error` names the reason then.
PP_EXPORT PpJs *pp_js_new(int64_t id, PpJsHost host, const char *prelude,
                          size_t memory_limit, char **error);
PP_EXPORT void pp_js_close(PpJs *js);

/// Runs code. `NULL` if everything went well, otherwise the error. After
/// `milliseconds` it stops.
PP_EXPORT char *pp_js_eval(PpJs *js, const char *code, const char *file,
                           int64_t milliseconds);

/// Sends JSON to the function from the prelude.
PP_EXPORT char *pp_js_send(PpJs *js, const char *message, int64_t milliseconds);

#ifdef __cplusplus
}
#endif
