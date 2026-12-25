// The C boundary between the Swift host and the Lean library.
// Lean's own header is committed in ../vendor (copied by `make lean` from the pinned toolchain).
#pragma once
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// Opaque to Swift (an OpaquePointer). lean.h defines the real lean_object, so the header
// uses its own name and the shim casts.
typedef struct cairn_obj cairn_obj;

// A Lean module initializer, `initialize_<package>_<Module>(builtin)`. It returns an IO result.
typedef cairn_obj *(*cairn_module_init)(uint8_t builtin);

// Session API (docs/embedding.md). One statically linked app per process.
// Adapters forward to the owned-argument exports below. The table is copied,
// context is borrowed through close. No calls back into the session from adapters,
// module initialization, text measurement or the synchronous frame reader.
#define CAIRN_SESSION_ABI 1
typedef struct cairn_session cairn_session;
typedef struct {
    cairn_module_init module;
    void *context;
    cairn_obj *(*init)(void *, uint32_t w, uint32_t h, uint32_t scale_percent);
    cairn_obj *(*step)(void *, cairn_obj *state, cairn_obj *events);
    cairn_obj *(*frame)(void *, cairn_obj *state);
} cairn_exports;

typedef enum {
    CAIRN_OK = 0, CAIRN_INVALID, CAIRN_WRONG_ABI, CAIRN_WRONG_MODULE,
    CAIRN_INIT_FAILED, CAIRN_NO_MEMORY, CAIRN_WRONG_THREAD, CAIRN_BUSY,
    CAIRN_BAD_EVENTS, CAIRN_BAD_FRAME, CAIRN_APP_FAILED
} cairn_status;

// Pass CAIRN_SESSION_ABI. First open fixes the module and panic policy. On
// failure *out is NULL. Use and close on this same thread (64 MiB stack).
cairn_status cairn_session_open(uint32_t abi, const cairn_exports *app, uint8_t exit_on_panic,
                                uint32_t w, uint32_t h, uint32_t scale_percent, cairn_session **out);
// Explicit byte profile, same exports and lifetime. Pin a fresh nonzero incarnation.
// First step must bootstrap with a clock before the first frame. See docs/documents.md.
#define CAIRN_DOCUMENT_VERSION 1
#define CAIRN_DOCUMENT_MAX_EVENTS 4096
#define CAIRN_DOCUMENT_MAX_BYTES 16777216
cairn_status cairn_document_session_open(uint32_t abi, const cairn_exports *app, uint8_t exit_on_panic,
    uint32_t w, uint32_t h, uint32_t scale_percent, uint64_t incarnation, cairn_session **out);
// One CAEV v2 batch (document sessions require CADE v1 instead).
// Input borrowed until return, copied before calling Lean.
cairn_status cairn_session_step(cairn_session *session, const uint8_t *events, size_t size);
// CAFR v13 or v14 (guarded), or CADF v1 only in document mode. Bytes are valid
// only inside read. Return false on decode failure.
// A bad frame faults this session. Read effects once per step, never per read.
typedef bool (*cairn_frame_reader)(void *context, const uint8_t *bytes, size_t size);
cairn_status cairn_session_frame(cairn_session *session, cairn_frame_reader read, void *context);
// Consumes the handle on success. Close even after a fault.
cairn_status cairn_session_close(cairn_session *session);

// Low-level compatibility helpers for direct Lean callers (benchmarks and fuzzers).
// Enter the same runtime/module as a session, aborting on error. Pair with thread_end.
void cairn_lean_enter(cairn_module_init module, uint8_t exit_on_panic);
// `cairn_lean_init` initializes the runtime on the calling thread, then runs each module
// initializer in order (each is idempotent); it aborts with Lean's error if one fails. Call it
// once per process. `exit_on_panic`: a Lean `panic!` aborts instead of returning a default value
// (the host sets it in debug builds).
void cairn_lean_init(const cairn_module_init *inits, size_t count, uint8_t exit_on_panic);
void cairn_lean_thread_begin(void);  // on every other thread Lean did not create, before calling in
void cairn_lean_thread_end(void);
void cairn_lean_inc(cairn_obj *o);
void cairn_lean_dec(cairn_obj *o);

// Byte arrays
cairn_obj *cairn_bytes_new(const uint8_t *data, size_t size);
const uint8_t *cairn_bytes_data(cairn_obj *b);
size_t cairn_bytes_size(cairn_obj *b);

// The framework's initializer, in libcairn_lean.a: `Cairn.Abi`, the top of what apps link (the
// `Cairn` umbrella also imports the proofs, which aren't linked). It must run before Lean
// measures text (`TextMetrics.host`, docs/render.md).
cairn_obj *initialize_cairn_Cairn_Abi(uint8_t builtin);

// Everything below is defined by the app's own library, which the app's executable links next to
// this one (bin/cairn-link, docs/package.md).

// The v1 app ABI (docs/runtime.md), exported by every v1 app. Every argument is owned
// (consumed): `step` consumes the state and the event bytes and returns the new state; `frame`
// consumes the state (lean_inc it first to keep it) and returns the frame bytes (docs/frame.md).
cairn_obj *cairn_app_init(uint32_t w, uint32_t h, uint32_t scale_percent);
cairn_obj *cairn_app_step(cairn_obj *state, cairn_obj *events);
cairn_obj *cairn_app_frame(cairn_obj *state);

// App libraries are Lean `module`s whose apps may `meta import` the claim commands (which use the
// Lean compiler). Their `runtime_` initializers run only what the app needs at run time; the full
// `initialize_*` would also initialize the commands, and so all of `Lean`, which the host does
// not link (docs/claims.md, "Linking"). An app declares its own (`cairn new` writes the
// declaration into Sources/C<App>/include).

#ifdef __cplusplus
}
#endif
