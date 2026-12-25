// A headless C host. Run in an empty output directory. No Swift or window system.
// The saved batches and frames can also drive another implementation (docs/embedding.md).
#include "fixture_app.h"
#include "metrics.h"
#include <string.h>

#define LE32(x) ((x) & 255), (((x) >> 8) & 255), (((x) >> 16) & 255), ((x) >> 24)
#define BATCH(n) 'C','A','E','V', 2,0,0,0, LE32(n)
#define CLOCK(ms) 18,0,0,0, LE32(ms),LE32(0), LE32(ms),LE32(0), LE32(0)
#define POINT LE32(38),LE32(343)  // inside ^21#1 at the fixed metrics
static const uint8_t boot[] = { BATCH(1), CLOCK(100) };
static const uint8_t like[] = {
    BATCH(4), CLOCK(110), 0,0,0,0, POINT, 1,0,0,0, POINT,LE32(1), 2,0,0,0, POINT
};
static const uint8_t refused[] = {
    BATCH(2), CLOCK(120), 19,2,0,0, LE32(0), LE32(429), LE32(0), LE32(0)
};

typedef struct { uint8_t *bytes; size_t size; } snapshot;

static void save(const char *file, const uint8_t *bytes, size_t size) {
    FILE *out = fopen(file, "wb");
    CHECK(out && fwrite(bytes, 1, size, out) == size && !fclose(out));
}

static uint32_t word(const uint8_t *p) {
    return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24;
}

// Copy before returning. This host inspects just the effects list and text.
// The Swift replay decodes every record independently.
static bool copy_frame(void *ctx, const uint8_t *bytes, size_t size) {
    snapshot *s = ctx;
    if (size < 44 || memcmp(bytes, (uint8_t[]){'C','A','F','R',13,0,0,0}, 8)) return false;
    // Skip the surfaces section. Expect zero effects or exactly one HTTP request.
    size_t surfaces = word(bytes + 12);
    if (surfaces > size - 44) return false;
    const uint8_t *effects = bytes + 16 + surfaces;
    size_t length = word(effects + 4);
    if (length > size - 44 - surfaces) return false;
    if (length == 0) {
        if (word(effects) != 0) return false;
    } else if (word(effects) != 1 || length < 8 || effects[8] != 5 || effects[9] != 3 ||
               word(effects + 12) != 0) return false;
    s->bytes = malloc(size);
    if (!s->bytes) return false;
    memcpy(s->bytes, bytes, size);
    s->size = size;
    return true;
}

static snapshot read_frame(cairn_session *s, const char *file) {
    snapshot result = {0};
    CHECK(cairn_session_frame(s, copy_frame, &result) == CAIRN_OK);
    save(file, result.bytes, result.size);
    return result;
}

static bool same(snapshot a, snapshot b) {
    return a.size == b.size && !memcmp(a.bytes, b.bytes, a.size);
}

static bool contains(snapshot s, const char *text) {
    size_t n = strlen(text);
    for (size_t i = 0; i + n <= s.size; ++i)
        if (!memcmp(s.bytes + i, text, n)) return true;
    return false;
}

static void send_batch(cairn_session *s, const char *file, const uint8_t *batch, size_t n) {
    save(file, batch, n);
    uint8_t *input = malloc(n);
    CHECK(input);
    memcpy(input, batch, n);
    CHECK(cairn_session_step(s, input, n) == CAIRN_OK);
    free(input);  // before frame
}

static void *replay(void *unused) {
    (void)unused;
    cairn_session *s;
    CHECK(cairn_session_open(CAIRN_SESSION_ABI, &fixture, 1, 480, 600, 200, &s) == CAIRN_OK);
    snapshot initial = read_frame(s, "initial.frame");
    CHECK(fixture_metrics_calls() && contains(initial, "♡ 0"));
    send_batch(s, "boot.events", boot, sizeof boot);
    snapshot ready = read_frame(s, "boot.frame");
    send_batch(s, "like.events", like, sizeof like);
    snapshot liked = read_frame(s, "like.frame");
    snapshot again = read_frame(s, "again.frame");
    CHECK(same(liked, again));
    uint8_t *list = liked.bytes + 16 + word(liked.bytes + 12);
    snapshot request = {list + 8, word(list + 4)};
    CHECK(!same(ready, liked) && contains(liked, "♥ 1") && contains(request, "PUT")
          && contains(request, "http://127.0.0.1:9/like/1"));

    // Consume the request only once, with a scripted refusal. No network I/O.
    send_batch(s, "refused.events", refused, sizeof refused);
    snapshot rollback = read_frame(s, "refused.frame");
    CHECK(!contains(rollback, "♥ 1") && contains(rollback, "Couldn't like post 1: the server said 429"));
    CHECK(cairn_session_close(s) == CAIRN_OK);

    CHECK(cairn_session_open(CAIRN_SESSION_ABI, &fixture, 1, 480, 600, 200, &s) == CAIRN_OK);
    snapshot fresh = read_frame(s, "restart.frame");
    CHECK(cairn_session_close(s) == CAIRN_OK && same(initial, fresh));
    printf("C fixture: %zu → %zu → %zu bytes, Like #1, PUT, repeat, 429 rollback, clean restart\n",
           ready.size, liked.size, rollback.size);
    free(initial.bytes); free(ready.bytes); free(liked.bytes);
    free(again.bytes); free(rollback.bytes); free(fresh.bytes);
    return NULL;
}

int main(void) {
    on_lean_thread(replay, NULL);
}
