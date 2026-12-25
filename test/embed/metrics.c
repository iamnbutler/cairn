// Strong replacement for lean/c/text_host.c's weak fallback in BOTH test
// binaries. Fixed 12 + 4 line, seven points per Unicode scalar, any font.
#include <stdint.h>
#include "metrics.h"
#include <assert.h>

static size_t calls;
size_t fixture_metrics_calls(void) { return calls; }

int32_t cairn_text_metrics(uint32_t family, uint32_t size, uint32_t weight, uint8_t style,
                           int32_t tracking, const uint8_t *utf8, size_t len, int32_t *out,
                           size_t cap) {
    (void)family; (void)size; (void)weight; (void)style; (void)tracking;
    size_t n = 0;
    for (size_t i = 0; i < len; ++i) n += (utf8[i] & 0xc0) != 0x80;
    assert(n <= INT32_MAX / 7);
    if (cap) {
        assert(out && cap == n + 3);
        out[0] = 12;
        out[1] = 4;
        for (size_t i = 0; i <= n; ++i) out[i + 2] = (int32_t)i * 7;
        ++calls;
    }
    return (int32_t)n + 3;
}
