// Exercise the failure paths against the same runtime and app as main.c.
#include "fixture_app.h"
#include <string.h>

static const uint8_t empty[] = {'C','A','E','V', 2,0,0,0, 0,0,0,0};

static cairn_session *open_app(const cairn_exports *app) {
    cairn_session *s;
    CHECK(cairn_session_open(CAIRN_SESSION_ABI, app, 1, 480, 600, 200, &s) == CAIRN_OK && s);
    return s;
}

static cairn_obj *fail_init(uint8_t builtin) { (void)builtin; return NULL; }

static cairn_obj *fail_step(void *ctx, cairn_obj *state, cairn_obj *events) {
    (void)ctx;
    cairn_lean_dec(state);
    cairn_lean_dec(events);
    return NULL;
}

static bool reject(void *ctx, const uint8_t *bytes, size_t n) {
    CHECK(bytes && n >= 44);
    *(bool *)ctx = true;
    return false;
}

static bool reenter(void *ctx, const uint8_t *bytes, size_t n) {
    CHECK(bytes && n >= 44);
    CHECK(cairn_session_close(ctx) == CAIRN_BUSY);
    CHECK(cairn_session_step(ctx, empty, sizeof empty) == CAIRN_BUSY);
    return true;
}

static void *other_thread(void *arg) {
    CHECK(cairn_session_step(arg, empty, sizeof empty) == CAIRN_WRONG_THREAD);
    CHECK(cairn_session_frame(arg, reenter, arg) == CAIRN_WRONG_THREAD);
    CHECK(cairn_session_close(arg) == CAIRN_WRONG_THREAD);
    cairn_session *own = open_app(&fixture);
    CHECK(cairn_session_frame(own, reenter, own) == CAIRN_OK);
    CHECK(cairn_session_close(own) == CAIRN_OK);
    return NULL;
}

// A real ByteArray with one header byte changed, or truncated.
static cairn_obj *corrupt(void *ctx, cairn_obj *state) {
    cairn_obj *original = cairn_app_frame(state);
    size_t n = cairn_bytes_size(original);
    uint8_t *bytes = malloc(n);
    CHECK(bytes && n >= 44);
    memcpy(bytes, cairn_bytes_data(original), n);
    cairn_lean_dec(original);
    int index = *(int *)ctx;
    if (index < 0) n = 8;
    else bytes[index] ^= 1;  // magic, v13 → v12, flags
    cairn_obj *bad = cairn_bytes_new(bytes, n);
    free(bytes);
    return bad;
}

static cairn_obj *versioned(void *ctx, cairn_obj *state) {
    cairn_lean_dec(state);
    uint8_t bytes[44] = {'C','A','F','R'};
    memcpy(bytes + 4, ctx, 4);
    return cairn_bytes_new(bytes, sizeof bytes);
}

static void versions(void) {
    uint8_t header[4] = {14, 0, 1, 0};
    cairn_exports app = fixture;
    app.context = header;
    app.frame = versioned;
    cairn_session *s = open_app(&app);
    for (int i = 1; i <= 3; ++i) {
        header[2] = i;
        CHECK(cairn_session_frame(s, reenter, s) == CAIRN_OK);
    }
    header[0] = 13;
    header[2] = 0;
    CHECK(cairn_session_frame(s, reenter, s) == CAIRN_BAD_FRAME);
    CHECK(cairn_session_close(s) == CAIRN_OK);
    s = open_app(&app);
    CHECK(cairn_session_frame(s, reenter, s) == CAIRN_OK);
    header[0] = 14;
    header[2] = 3;
    CHECK(cairn_session_frame(s, reenter, s) == CAIRN_BAD_FRAME);
    CHECK(cairn_session_close(s) == CAIRN_OK);
    const uint8_t bad[][4] = {{14,0,0,0}, {14,0,4,0}, {14,0,3,1}, {14,1,1,0}};
    for (size_t i = 0; i < sizeof bad / sizeof *bad; ++i) {
        memcpy(header, bad[i], sizeof header);
        s = open_app(&app);
        CHECK(cairn_session_frame(s, reenter, s) == CAIRN_BAD_FRAME);
        CHECK(cairn_session_close(s) == CAIRN_OK);
    }
}

static void *probe(void *arg) {
    cairn_exports bad = fixture;
    bad.module = fail_init;
    cairn_session *s;
    if (arg && !strcmp(arg, "failure")) {
        CHECK(cairn_session_open(1, &bad, 1, 1, 1, 100, &s) == CAIRN_INIT_FAILED && !s);
        CHECK(cairn_session_open(1, &fixture, 1, 1, 1, 100, &s) == CAIRN_INIT_FAILED && !s);
        return NULL;
    }
    CHECK(cairn_session_open(2, &fixture, 1, 1, 1, 100, &s) == CAIRN_WRONG_ABI && !s);
    CHECK(cairn_session_open(1, NULL, 1, 1, 1, 100, &s) == CAIRN_INVALID && !s);
    CHECK(cairn_session_close(NULL) == CAIRN_INVALID);
    s = open_app(&fixture);
    on_lean_thread(other_thread, s);

    CHECK(cairn_session_step(s, NULL, 1) == CAIRN_INVALID);
    CHECK(cairn_session_step(s, empty, SIZE_MAX) == CAIRN_INVALID);
    CHECK(cairn_session_step(s, empty, sizeof empty - 1) == CAIRN_BAD_EVENTS);
    for (int i = 0; i < 8; ++i) {
        uint8_t bytes[sizeof empty];
        memcpy(bytes, empty, sizeof bytes);
        bytes[i] ^= 1;
        CHECK(cairn_session_step(s, bytes, sizeof bytes) == CAIRN_BAD_EVENTS);
    }
    CHECK(cairn_session_step(s, empty, sizeof empty) == CAIRN_OK);
    CHECK(cairn_session_frame(s, NULL, NULL) == CAIRN_INVALID);
    CHECK(cairn_session_frame(s, reenter, s) == CAIRN_OK);
    CHECK(cairn_session_close(s) == CAIRN_OK);
    // Closing the final session doesn't allow switching modules.
    CHECK(cairn_session_open(1, &bad, 1, 1, 1, 100, &s) == CAIRN_WRONG_MODULE && !s);

    bad = fixture;
    bad.step = fail_step;
    s = open_app(&bad);
    CHECK(cairn_session_step(s, empty, sizeof empty) == CAIRN_APP_FAILED);
    CHECK(cairn_session_frame(s, reenter, s) == CAIRN_APP_FAILED);
    CHECK(cairn_session_close(s) == CAIRN_OK);

    for (int i = -1; i <= 8; ++i) {
        cairn_exports app = fixture;
        app.context = &i;
        if (i < 8) app.frame = corrupt;
        s = open_app(&app);
        bool called = false;
        CHECK(cairn_session_frame(s, reject, &called) == CAIRN_BAD_FRAME);
        CHECK(called == (i == 8));  // only a valid header reaches the reader
        CHECK(cairn_session_frame(s, reenter, s) == CAIRN_BAD_FRAME);
        CHECK(cairn_session_step(s, empty, sizeof empty) == CAIRN_BAD_FRAME);
        CHECK(cairn_session_close(s) == CAIRN_OK);
    }
    versions();
    puts("C errors: incompatible module, thread, reentry, events, frame headers and reader rejection passed");
    return NULL;
}

int main(int argc, char **argv) {
    on_lean_thread(probe, argc == 2 ? argv[1] : NULL);
}
