#include "bench_types.h"

extern void paint_string(u32 row, u32 col, const char *s, u32 len);
extern void display_wipe(u32 rows);

static u32 get_cacr(void)
{
    u32 v;
    asm volatile("movec %%cacr,%0" : "=d"(v) :: "memory");
    return v;
}

static void set_cacr(u32 v)
{
    asm volatile("movec %0,%%cacr" :: "d"(v) : "memory");
}

static void flush_code(void) { set_cacr(get_cacr() | 8); }

#include "checks.h"

static void hex(u32 row, u32 col, word n)
{
    char s[9];
    s[8] = 0;
    for (int i = 7; i >= 0; --i, n >>= 4)
        s[i] = "0123456789ABCDEF"[n & 15];
    paint_string(row, col, s, 8);
}

asm(".section .text._payload_start,\"ax\"\n"
    ".global _payload_start\n"
    "_payload_start: move.w #0x2700,%sr\n"
    "move.l #0x80000,%sp\n"
    "jsr run_cache\n"
    "1: bra.s 1b\n.text");

void run_cache(void)
{
    static const word modes[] = {0, 1, 0x100, 0x101, 0x111, 0x1101, 0x1111,
                                 0x2101, 0x3111, 0x303, 0, 0x101};
    word saved = get_cacr();
    display_wipe(320);
    paint_string(8, 2, "68030 CACHE TEST   ORIGINAL", 26);
    hex(8, 30, saved);
    paint_string(24, 2, "CACR      RESULT   STEP     OFFSET   EXPECT   ACTUAL", 52);
    for (word i = 0; i < sizeof modes / sizeof modes[0]; ++i) {
        word row = 40 + 16*i;
        Failure f;
        hex(row, 2, modes[i]);
        paint_string(row, 12, "RUN", 8);
        set_cacr(modes[i] | 0x808);
        word observed = get_cacr();
        int ok = observed == modes[i];
        if (!ok) f = (Failure){"cacr", 0, 0, modes[i], observed};
        else ok = check_memory((volatile word *)0x51000, 0x68030, &f);
        set_cacr(saved | 0x808);
        if (!ok) {
            paint_string(row, 12, f.test, 8);
            hex(row, 21, f.step);
            hex(row, 30, f.offset);
            hex(row, 39, f.expected);
            hex(row, 48, f.actual);
            paint_string(244, 2, "FAIL", 4);
            return;
        }
        paint_string(row, 12, "PASS", 8);
    }
    paint_string(244, 2, "PASS   EJECT DISK AND RESET", 28);
}
