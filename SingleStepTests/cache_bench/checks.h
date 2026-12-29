#include <stdint.h>

typedef uint32_t word;
typedef struct {
    const char *test;
    word step, offset, expected, actual;
} Failure;

static word next_random(word x)
{
    x ^= x << 13;
    x ^= x >> 17;
    return x ^ (x << 5);
}

/* Insert each new node after a randomly selected earlier node. */
static inline void ring(word *p, word count)
{
    word seed = 0x68030;
    p[0] = 0;
    for (word i = 1; i < count; ++i) {
        seed = next_random(seed);
        word j = seed % i;
        p[i] = p[j];
        p[j] = i * 4;
    }
}

#define CHECK(name, pos, want, got) do { \
    word expected = (want), actual = (got); \
    if (expected != actual) { \
        *failure = (Failure){name, step, pos, expected, actual}; \
        return 0; \
    } \
} while (0)

static int check_memory(volatile word *ram, word seed, Failure *failure)
{
    word step, gap, i;
    for (gap = 64; gap <= 8192; gap *= 128) {
        for (step = 0; step < 256; ++step) {
            i = step & 63;
            seed = next_random(seed);
            ram[i] = seed;
            ram[i + gap] = ~seed;
            CHECK("alias", i * 4, seed, ram[i]);
            CHECK("alias", (i + gap) * 4, ~seed, ram[i + gap]);
        }
    }

    for (i = 0; i < 16384; ++i)
        ram[i] = seed ^ (i * 0x10204081u);
    for (step = 0; step < 16384; ++step) {
        i = (step * 7919u) & 16383;
        CHECK("scatter", i * 4, seed ^ (i * 0x10204081u), ram[i]);
    }

#ifdef __m68k__
    for (step = 0; step < 256; ++step) {
        word size = 1u << ((step >> 4) % 3);
        word pos = step & 15;
        uint8_t bytes[20];
        volatile uint8_t *p = (volatile uint8_t *)ram + pos;
        seed = next_random(seed);
        for (i = 0; i < 5; ++i) {
            ram[i] = 0xa55aa55a;
            CHECK("prime", i * 4, 0xa55aa55a, ram[i]);
        }
        for (i = 0; i < 20; ++i)
            bytes[i] = i & 1 ? 0x5a : 0xa5;
        for (i = 0; i < size; ++i)
            bytes[pos + i] = seed >> (8 * (size - 1 - i));

        if (size == 1) *p = seed;
        else if (size == 2)
            asm volatile("move.w %0,(%1)" :: "d"(seed), "a"(p) : "memory", "cc");
        else
            asm volatile("move.l %0,(%1)" :: "d"(seed), "a"(p) : "memory", "cc");

        word readback;
        asm volatile("move.l (%1),%0" : "=d"(readback) : "a"(p) : "memory", "cc");
        for (i = 0; i < 4; ++i)
            CHECK("split", pos+i, bytes[pos+i], (readback >> (24-8*i)) & 255);
        for (i = 0; i < 20; ++i)
            CHECK("merge", i, bytes[i], ((volatile uint8_t *)ram)[i]);
        for (i = 0; i < 5; ++i)
            (void)ram[i + 8192];
        for (i = 0; i < 20; ++i)
            CHECK("evict", i, bytes[i], ((volatile uint8_t *)ram)[i]);
    }

    for (step = 0; step < 64; ++step) {
        ram[0] = 0x70004e75u | (step << 16); /* moveq #step,d0; rts */
        flush_code();
        CHECK("code", 0, step, ((word (*)(void))ram)());
    }
#endif
    return 1;
}
