#pragma once
#include "fixture.h"
#include <stdio.h>
#include <stdlib.h>

#define CHECK(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "%s:%d: %s failed\n", __FILE__, __LINE__, #condition); \
        exit(1); \
    } \
} while (0)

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
