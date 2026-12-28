#include "pp_js.h"

#include <stdlib.h>
#include <string.h>

#include "quickjs/quickjs.h"

#if defined(_WIN32)
#include <windows.h>
static int64_t now_ms(void) { return (int64_t)GetTickCount64(); }
#else
#include <time.h>
static int64_t now_ms(void) {
  struct timespec time;
  clock_gettime(CLOCK_MONOTONIC, &time);
  return (int64_t)time.tv_sec * 1000 + time.tv_nsec / 1000000;
}
#endif

struct PpJs {
  int64_t id;
  PpJsHost host;
  JSRuntime *runtime;
  JSContext *context;
  JSValue receiver;
  int64_t deadline;
  // JavaScript can already be running again, called from the app.
  int depth;
  // Rejected promises that nobody handles yet, with their reason.
  JSValue rejected[32];
  int rejected_count;
};

void *pp_js_alloc(size_t size) { return malloc(size); }
void pp_js_free(void *memory) { free(memory); }

size_t pp_js_length(const char *text) { return strlen(text); }

static char *copy(const char *text) {
  size_t size = strlen(text) + 1;
  char *result = malloc(size);
  if (result) memcpy(result, text, size);
  return result;
}

static int interrupted(JSContext *context, void *opaque) {
  PpJs *js = opaque;
  return js->deadline > 0 && now_ms() > js->deadline;
}

// Text and call stack of the pending error.
static char *take_error(JSContext *context) {
  JSValue error = JS_GetException(context);
  const char *text = JS_ToCString(context, error);
  char *result = NULL;
  JSValue stack = JS_IsError(error)
                      ? JS_GetPropertyStr(context, error, "stack")
                      : JS_UNDEFINED;
  const char *trace = JS_IsString(stack) ? JS_ToCString(context, stack) : NULL;
  if (text) {
    size_t size = strlen(text) + (trace ? strlen(trace) : 0) + 2;
    result = malloc(size);
    if (result) {
      strcpy(result, text);
      if (trace && *trace) {
        strcat(result, "\n");
        strcat(result, trace);
      }
    }
  }
  if (trace) JS_FreeCString(context, trace);
  if (text) JS_FreeCString(context, text);
  JS_FreeValue(context, stack);
  JS_FreeValue(context, error);
  if (!result) {
    // Reading the error can fail too.
    JS_FreeValue(context, JS_GetException(context));
    result = copy("Unknown error");
  }
  return result;
}

static JSValue call_host(JSContext *context, JSValueConst self, int argc,
                         JSValueConst *argv) {
  PpJs *js = JS_GetContextOpaque(context);
  if (argc < 2) return JS_UNDEFINED;
  const char *name = JS_ToCString(context, argv[0]);
  if (!name) return JS_EXCEPTION;
  const char *args = JS_ToCString(context, argv[1]);
  if (!args) {
    JS_FreeCString(context, name);
    return JS_EXCEPTION;
  }
  char *answer = js->host(js->id, name, args);
  JS_FreeCString(context, name);
  JS_FreeCString(context, args);
  if (!answer) return JS_UNDEFINED;
  JSValue result = JS_NewString(context, answer);
  free(answer);
  return result;
}

static const char digits[] =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

// Bytes as Base64 and back. In JavaScript this took too long for images.
static JSValue encode_bytes(JSContext *context, JSValueConst self, int argc,
                            JSValueConst *argv) {
  size_t size = 0;
  uint8_t *bytes = JS_GetUint8Array(context, &size, argv[0]);
  if (!bytes && JS_HasException(context)) return JS_EXCEPTION;
  size_t length = (size + 2) / 3 * 4;
  char *text = malloc(length + 1);
  if (!text) return JS_ThrowOutOfMemory(context);
  char *out = text;
  for (size_t i = 0; i < size; i += 3) {
    uint32_t bits = (uint32_t)bytes[i] << 16;
    if (i + 1 < size) bits |= (uint32_t)bytes[i + 1] << 8;
    if (i + 2 < size) bits |= bytes[i + 2];
    *out++ = digits[bits >> 18];
    *out++ = digits[bits >> 12 & 63];
    *out++ = i + 1 < size ? digits[bits >> 6 & 63] : '=';
    *out++ = i + 2 < size ? digits[bits & 63] : '=';
  }
  JSValue result = JS_NewStringLen(context, text, length);
  free(text);
  return result;
}

static int digit_of(char c) {
  if (c >= 'A' && c <= 'Z') return c - 'A';
  if (c >= 'a' && c <= 'z') return c - 'a' + 26;
  if (c >= '0' && c <= '9') return c - '0' + 52;
  if (c == '+' || c == '-') return 62;
  if (c == '/' || c == '_') return 63;
  return -1;
}

static JSValue decode_bytes(JSContext *context, JSValueConst self, int argc,
                            JSValueConst *argv) {
  size_t length = 0;
  const char *text = JS_ToCStringLen(context, &length, argv[0]);
  if (!text) return JS_EXCEPTION;
  uint8_t *bytes = malloc(length / 4 * 3 + 3);
  if (!bytes) {
    JS_FreeCString(context, text);
    return JS_ThrowOutOfMemory(context);
  }
  size_t size = 0;
  uint32_t bits = 0;
  int count = 0;
  for (size_t i = 0; i < length; i++) {
    int digit = digit_of(text[i]);
    if (digit < 0) continue;
    bits = bits << 6 | (uint32_t)digit;
    if (++count == 4) {
      bytes[size++] = (uint8_t)(bits >> 16);
      bytes[size++] = (uint8_t)(bits >> 8);
      bytes[size++] = (uint8_t)bits;
      bits = 0;
      count = 0;
    }
  }
  if (count == 3) {
    bytes[size++] = (uint8_t)(bits >> 10);
    bytes[size++] = (uint8_t)(bits >> 2);
  } else if (count == 2) {
    bytes[size++] = (uint8_t)(bits >> 4);
  }
  JS_FreeCString(context, text);
  JSValue result = JS_NewUint8ArrayCopy(context, bytes, size);
  free(bytes);
  return result;
}

static void forget_rejected(PpJs *js, int index) {
  JS_FreeValue(js->context, js->rejected[index]);
  js->rejected[index] = js->rejected[--js->rejected_count];
}

// A promise is often only handled shortly after it was rejected.
static void track_rejection(JSContext *context, JSValueConst promise,
                            JSValueConst reason, bool handled, void *opaque) {
  PpJs *js = opaque;
  if (!handled) {
    if (js->rejected_count < 32) {
      js->rejected[js->rejected_count++] = JS_DupValue(context, promise);
    }
    return;
  }
  for (int i = 0; i < js->rejected_count; i++) {
    if (JS_IsStrictEqual(context, js->rejected[i], promise)) {
      forget_rejected(js, i);
      return;
    }
  }
}

// Reports what nobody handles even now.
static void report_rejected(PpJs *js) {
  while (js->rejected_count > 0) {
    JS_Throw(js->context, JS_PromiseResult(js->context, js->rejected[0]));
    forget_rejected(js, 0);
    char *text = take_error(js->context);
    if (!text) continue;
    free(js->host(js->id, "rejected", text));
    free(text);
  }
}

static void enter(PpJs *js, int64_t milliseconds) {
  if (js->depth++ > 0) return;
  // Dart may change the thread between two calls.
  JS_UpdateStackTop(js->runtime);
  js->deadline = milliseconds > 0 ? now_ms() + milliseconds : 0;
}

// Works through promises as soon as the outermost call ends.
static char *leave(PpJs *js, JSValue value) {
  char *error = JS_IsException(value) ? take_error(js->context) : NULL;
  JS_FreeValue(js->context, value);
  if (--js->depth > 0) return error;
  JSContext *context;
  int state;
  while ((state = JS_ExecutePendingJob(js->runtime, &context)) != 0) {
    if (state > 0) continue;
    char *text = take_error(context);
    if (error) {
      free(text);
    } else {
      error = text;
    }
    if (interrupted(js->context, js)) break;
  }
  js->deadline = 0;
  report_rejected(js);
  return error;
}

PpJs *pp_js_new(int64_t id, PpJsHost host, const char *prelude,
                size_t memory_limit, char **error) {
  *error = NULL;
  PpJs *js = calloc(1, sizeof(PpJs));
  if (!js) return NULL;
  js->id = id;
  js->host = host;
  js->receiver = JS_UNDEFINED;
  js->runtime = JS_NewRuntime();
  js->context = js->runtime ? JS_NewContext(js->runtime) : NULL;
  if (!js->context) {
    pp_js_close(js);
    return NULL;
  }
  JS_SetMemoryLimit(js->runtime, memory_limit);
  // On iOS the main thread only has one megabyte.
  JS_SetMaxStackSize(js->runtime, 512 * 1024);
  JS_SetContextOpaque(js->context, js);
  JS_SetInterruptHandler(js->runtime, interrupted, js);
  JS_SetHostPromiseRejectionTracker(js->runtime, track_rejection, js);

  enter(js, 0);
  JSValue made = JS_Eval(js->context, prelude, strlen(prelude), "penpot.js",
                         JS_EVAL_TYPE_GLOBAL | JS_EVAL_FLAG_STRICT);
  if (!JS_IsException(made)) {
    JSValue args[] = {
        JS_NewCFunction(js->context, call_host, "host", 2),
        JS_NewCFunction(js->context, encode_bytes, "encode", 1),
        JS_NewCFunction(js->context, decode_bytes, "decode", 1),
    };
    js->receiver = JS_Call(js->context, made, JS_UNDEFINED, 3, args);
    for (int i = 0; i < 3; i++) JS_FreeValue(js->context, args[i]);
  }
  JSValue result = JS_IsException(made) ? JS_EXCEPTION
                   : JS_IsException(js->receiver) ? JS_EXCEPTION
                                                  : JS_UNDEFINED;
  JS_FreeValue(js->context, made);
  *error = leave(js, result);
  if (*error) {
    js->receiver = JS_UNDEFINED;
    pp_js_close(js);
    return NULL;
  }
  return js;
}

void pp_js_close(PpJs *js) {
  if (!js) return;
  if (js->context) {
    while (js->rejected_count > 0) forget_rejected(js, 0);
    JS_FreeValue(js->context, js->receiver);
    JS_FreeContext(js->context);
  }
  if (js->runtime) JS_FreeRuntime(js->runtime);
  free(js);
}

char *pp_js_eval(PpJs *js, const char *code, const char *file,
                 int64_t milliseconds) {
  enter(js, milliseconds);
  return leave(js, JS_Eval(js->context, code, strlen(code), file,
                           JS_EVAL_TYPE_GLOBAL));
}

char *pp_js_send(PpJs *js, const char *message, int64_t milliseconds) {
  enter(js, milliseconds);
  JSValue text = JS_NewString(js->context, message);
  JSValue result =
      JS_Call(js->context, js->receiver, JS_UNDEFINED, 1, &text);
  JS_FreeValue(js->context, text);
  return leave(js, result);
}
