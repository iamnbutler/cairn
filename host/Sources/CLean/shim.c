// lean.h narrows 64-bit values on purpose; the package builds without unsafe flags, so the
// warning is silenced here rather than with -Wno-shorten-64-to-32.
#pragma clang diagnostic ignored "-Wshorten-64-to-32"
#include "cairn_lean.h"
#include <lean/lean.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

// Declared by the runtime but not in lean.h.
extern void lean_initialize_thread(void);
extern void lean_finalize_thread(void);
extern void lean_initialize_runtime_module(void);

#define L(o) ((lean_object *)(o))
#define C(o) ((cairn_obj *)(o))

// Module initializers are process-wide and not thread safe. A failed initializer
// may already have marked itself initialized. Never retry it or switch apps.
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static bool started;
static cairn_status startup;
static cairn_module_init module;
static _Thread_local size_t registrations;

void cairn_lean_thread_begin(void) {
    if (registrations++ == 0) lean_initialize_thread();
}

void cairn_lean_thread_end(void) {
    if (--registrations == 0) lean_finalize_thread();
}

static cairn_status initialize(const cairn_module_init *inits, size_t count, uint8_t exit_on_panic) {
    lean_initialize_runtime_module();  // includes this first thread
    registrations = 1;
    lean_set_exit_on_panic(exit_on_panic != 0);
    for (size_t i = 0; i < count; i++) {
        lean_object *res = L(inits[i](1));
        if (!res || !lean_io_result_is_ok(res)) {
            if (res) { lean_io_result_show_error(res); lean_dec_ref(res); }
            cairn_lean_thread_end();
            return CAIRN_INIT_FAILED;
        }
        lean_dec_ref(res);
    }
    lean_io_mark_end_initialization();
    return CAIRN_OK;
}

static cairn_status enter(cairn_module_init requested, uint8_t exit_on_panic) {
    pthread_mutex_lock(&lock);
    cairn_status result = startup;
    if (!started) {
        started = true;
        module = requested;
        const cairn_module_init inits[] = { initialize_cairn_Cairn_Abi, module };
        startup = result = initialize(inits, 2, exit_on_panic);
    } else if (result == CAIRN_OK) {
        if (module != requested) result = CAIRN_WRONG_MODULE;
        else cairn_lean_thread_begin();
    }
    pthread_mutex_unlock(&lock);
    return result;
}

void cairn_lean_enter(cairn_module_init app, uint8_t exit_on_panic) {
    if (!app || enter(app, exit_on_panic) != CAIRN_OK) abort();
}

void cairn_lean_init(const cairn_module_init *inits, size_t count, uint8_t exit_on_panic) {
    if (count == 2 && inits[0] == initialize_cairn_Cairn_Abi) {
        cairn_lean_enter(inits[1], exit_on_panic);
        return;
    }
    pthread_mutex_lock(&lock);
    if (started || initialize(inits, count, exit_on_panic) != CAIRN_OK) abort();
    started = true;  // an arbitrary module list cannot be reused by sessions
    pthread_mutex_unlock(&lock);
}

void cairn_lean_inc(cairn_obj *o) { lean_inc(L(o)); }
void cairn_lean_dec(cairn_obj *o) { lean_dec(L(o)); }

cairn_obj *cairn_bytes_new(const uint8_t *data, size_t size) {
    lean_object *b = lean_alloc_sarray(1, size, size);
    if (size) memcpy(lean_sarray_cptr(b), data, size);
    return C(b);
}
const uint8_t *cairn_bytes_data(cairn_obj *b) { return lean_sarray_cptr(L(b)); }
size_t cairn_bytes_size(cairn_obj *b) { return lean_sarray_size(L(b)); }

struct cairn_session {
    pthread_t owner;
    cairn_exports app;
    cairn_obj *state;
    cairn_status status;
    uint64_t document;  // zero uses the original session protocol
    uint8_t frame_version;  // pinned on the first read
};

cairn_status cairn_session_open(uint32_t abi, const cairn_exports *app, uint8_t exit_on_panic,
                                uint32_t w, uint32_t h, uint32_t scale, cairn_session **out) {
    if (!out) return CAIRN_INVALID;
    *out = NULL;
    if (abi != CAIRN_SESSION_ABI) return CAIRN_WRONG_ABI;
    if (!app || !app->module || !app->init || !app->step || !app->frame) return CAIRN_INVALID;
    cairn_session *s = malloc(sizeof *s);
    if (!s) return CAIRN_NO_MEMORY;
    cairn_status result = enter(app->module, exit_on_panic);
    if (result != CAIRN_OK) { free(s); return result; }
    *s = (cairn_session){ .owner = pthread_self(), .app = *app,
                          .state = app->init(app->context, w, h, scale) };
    if (!s->state) {
        cairn_session_close(s);
        return CAIRN_APP_FAILED;
    }
    *out = s;
    return CAIRN_OK;
}

cairn_status cairn_document_session_open(uint32_t abi, const cairn_exports *app, uint8_t exit_on_panic,
    uint32_t w, uint32_t h, uint32_t scale, uint64_t incarnation, cairn_session **out) {
    if (!incarnation) {
        if (out) *out = NULL;
        return CAIRN_INVALID;
    }
    cairn_status result = cairn_session_open(abi, app, exit_on_panic, w, h, scale, out);
    if (result == CAIRN_OK) (*out)->document = incarnation;
    return result;
}

// Common envelope. The profile and incarnation are fixed before any application code
// can see a batch. The Lean decoder and synchronous frame reader validate the bodies.
static bool document_header(const uint8_t *p, size_t n, const char *magic, uint64_t session) {
    if (n < 16 || n > CAIRN_DOCUMENT_MAX_BYTES || memcmp(p, magic, 4) ||
        p[4] != CAIRN_DOCUMENT_VERSION || p[5] || p[6] || p[7]) return false;
    for (int i = 0; i < 8; i++)
        if (p[8+i] != (uint8_t)(session >> (8*i))) return false;
    return true;
}

static cairn_status check(cairn_session *s) {
    if (!s) return CAIRN_INVALID;
    if (!pthread_equal(s->owner, pthread_self())) return CAIRN_WRONG_THREAD;
    return s->status;
}

cairn_status cairn_session_step(cairn_session *s, const uint8_t *events, size_t size) {
    cairn_status status = check(s);
    if (status != CAIRN_OK) return status;
    if (!events || lean_alloc_sarray_would_overflow(1, size)) return CAIRN_INVALID;
    static const uint8_t header[] = {'C','A','E','V', 2,0,0,0};
    if (s->document) {
        if (size < 20 || !document_header(events, size, "CADE", s->document) ||
            events[18] || events[19] || events[16] + 256 * events[17] > CAIRN_DOCUMENT_MAX_EVENTS)
            return CAIRN_BAD_EVENTS;
    } else if (size < 12 || memcmp(events, header, sizeof header)) return CAIRN_BAD_EVENTS;
    s->status = CAIRN_BUSY;
    // Both arguments are consumed. Keeping a second state reference forces copies.
    s->state = s->app.step(s->app.context, s->state, cairn_bytes_new(events, size));
    s->status = s->state ? CAIRN_OK : CAIRN_APP_FAILED;
    return s->status;
}

cairn_status cairn_session_frame(cairn_session *s, cairn_frame_reader read, void *context) {
    cairn_status status = check(s);
    if (status != CAIRN_OK) return status;
    if (!read) return CAIRN_INVALID;
    s->status = CAIRN_BUSY;
    cairn_lean_inc(s->state);  // frame consumes its argument too
    cairn_obj *frame = s->app.frame(s->app.context, s->state);
    bool ok = false;
    if (frame) {
        const uint8_t *bytes = cairn_bytes_data(frame);
        size_t size = cairn_bytes_size(frame);
        if (s->document) {
            // Envelope, title, edited, binding, vote, request count and CAFR.
            if (size >= 71 && document_header(bytes, size, "CADF", s->document))
                ok = read(context, bytes, size);
        } else if (size >= 44 && !memcmp(bytes, "CAFR", 4) && !bytes[5] && !bytes[7] &&
            ((bytes[4] == 13 && !bytes[6]) ||
             (bytes[4] == 14 && bytes[6] >= 1 && bytes[6] <= 3)) &&
            (!s->frame_version || bytes[4] == s->frame_version)) {
            s->frame_version = bytes[4];
            ok = read(context, bytes, size);
        }
        cairn_lean_dec(frame);
    }
    s->status = ok ? CAIRN_OK : CAIRN_BAD_FRAME;
    return s->status;
}

cairn_status cairn_session_close(cairn_session *s) {
    cairn_status status = check(s);
    if (status == CAIRN_INVALID || status == CAIRN_WRONG_THREAD || status == CAIRN_BUSY) return status;
    if (s->state) cairn_lean_dec(s->state);
    free(s);
    cairn_lean_thread_end();
    return CAIRN_OK;
}
