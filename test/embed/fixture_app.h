#pragma once
#include "fixture.h"
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>

#define CHECK(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "%s:%d: %s failed\n", __FILE__, __LINE__, #condition); \
        exit(1); \
    } \
} while (0)

// Give every session owner the same stack as Engine's Lean thread.
static void on_lean_thread(void *(*run)(void *), void *arg) {
    pthread_t thread;
    pthread_attr_t attr;
    CHECK(!pthread_attr_init(&attr) && !pthread_attr_setstacksize(&attr, 64 << 20));
    CHECK(!pthread_create(&thread, &attr, run, arg));
    CHECK(!pthread_attr_destroy(&attr) && !pthread_join(thread, NULL));
}

// Only the executable names the app's four symbols.
static cairn_obj *start(void *ctx, uint32_t w, uint32_t h, uint32_t scale) {
    (void)ctx;
    return cairn_app_init(w, h, scale);
}
static cairn_obj *step(void *ctx, cairn_obj *state, cairn_obj *events) {
    (void)ctx;
    return cairn_app_step(state, events);
}
static cairn_obj *frame(void *ctx, cairn_obj *state) {
    (void)ctx;
    return cairn_app_frame(state);
}
static const cairn_exports fixture = {
    runtime_initialize_fixture_Fixture_Abi, NULL, start, step, frame
};
