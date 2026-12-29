#include <Gestalt.h>
#include <Events.h>
#include <MacMemory.h>
#include <stdio.h>
#include <stdint.h>

/* _HWPriv returns the previous enable state in A0. */
static int swap_cache(int selector, int enable)
{
    register long d0 asm("d0") = selector;
    register long a0 asm("a0") = enable;
    asm volatile(".word 0xa198" : "+d"(d0), "+a"(a0) :: "d1", "a1", "cc", "memory");
    return (short)a0 != 0;
}

static void flush_code(void) { HWPriv(1, 0); }

#include "checks.h"

static FILE *logfile;
static int log_error;
static word *ram;

static void record(const char *line)
{
    if (logfile && (fprintf(logfile, "%s\n", line) < 0 || fflush(logfile)))
        log_error = 1;
}

static int set_mode(int mode)
{
    return swap_cache(0, mode & 1) | (swap_cache(2, mode >> 1) << 1);
}

static int begin_mode(int mode)
{
    int old = set_mode(mode);
    HWPriv(1, 0);
    HWPriv(3, 0);
    return old;
}

/* All sizes divide 262144. One full warm traversal precedes timing. */
static word chase(word bytes, word steps)
{
    word offset = 0;
    word mask = bytes - 4;
    word loops = steps / 8 - 1;
    asm volatile("1:\n.rept 8\n"
                 "move.l (%2,%0.l),%0\n"
                 "and.l %3,%0\n.endr\n"
                 "dbra %1,1b"
                 : "+&d"(offset), "+&d"(loops)
                 : "a"(ram), "d"(mask) : "cc", "memory");
    return offset;
}

static word timed_data(word bytes, word *elapsed)
{
    word result = chase(bytes, bytes / 4);
    word start = TickCount();
    result |= chase(bytes, 262144);
    *elapsed = TickCount() - start;
    return result;
}

/* Equal work at three instruction footprints. DBRA branches to ADDQ #1,D0. */
static void generate_loop(word adds)
{
    uint16_t *p = (uint16_t *)ram;
    for (word i = 0; i < adds; ++i) p[i] = 0x5280;
    p[adds] = 0x51c9;
    p[adds+1] = -2 * (adds + 1);
    p[adds+2] = 0x4e75;
    flush_code();
}

static word timed_code(word adds, word *elapsed)
{
    word start = TickCount();
    register word sum asm("d0") = 0;
    register word loops asm("d1") = 1048576 / adds - 1;
    asm volatile("jsr (%2)" : "+d"(sum), "+d"(loops) : "a"(ram) : "cc", "memory");
    word result = sum;
    *elapsed = TickCount() - start;
    return result;
}

static int measure(int mode, word size, int code)
{
    char line[192];
    word ticks, actual;
    if (code) generate_loop(size);
    else ring(ram, size / 4);
    int old = begin_mode(mode);
    actual = code ? timed_code(size, &ticks) : timed_data(size, &ticks);
    int observed = set_mode(old);
    word expected = code ? 1048576 : 0;
    int ok = observed == mode && actual == expected;
    unsigned long bytes = code ? size * 2 + 4 : size;
    sprintf(line, "{\"test\":\"%s\",\"mode\":%d,\"observed\":%d,\"bytes\":%lu,"
            "\"ticks\":%lu,\"expected\":%lu,\"actual\":%lu,\"pass\":%d}",
            code ? "code" : "data", mode, observed, bytes, (unsigned long)ticks,
            (unsigned long)expected, (unsigned long)actual, ok);
    record(line);
    printf("%c %7lu B %5lu ticks%s\n", code ? 'I' : 'D', bytes,
           (unsigned long)ticks, ok ? "" : " FAIL");
    if (!ok) printf("%s\n", line);
    return ok;
}

static int verify(int mode, word pass)
{
    Failure f;
    char line[224];
    int old = begin_mode(mode);
    int ok = check_memory(ram, 0x68030 + pass, &f);
    int observed = set_mode(old);
    if (observed != mode) {
        f = (Failure){"mode", 0, 0, mode, observed};
        ok = 0;
    }
    if (ok)
        sprintf(line, "{\"test\":\"checks\",\"mode\":%d,\"round\":%lu,\"pass\":1}",
                mode, (unsigned long)pass);
    else {
        sprintf(line, "{\"test\":\"%s\",\"mode\":%d,\"round\":%lu,\"step\":%lu,"
                "\"offset\":%lu,\"expected\":%lu,\"actual\":%lu,\"pass\":0}",
                f.test, mode, (unsigned long)pass, (unsigned long)f.step,
                (unsigned long)f.offset, (unsigned long)f.expected, (unsigned long)f.actual);
        printf("FAIL %s\n", line);
    }
    record(line);
    return ok;
}

static int run(void)
{
    static const char *names[] = {"off", "I", "D", "I+D"};
    for (int mode = 0; mode < 4; ++mode) {
        printf("\033[H\033[2J68030 cache %s   Checking RAM and code...\n", names[mode]);
        if (!verify(mode, 0)) return 0;
        for (word bytes = 64; bytes <= 1048576; bytes *= 2)
            if (!measure(mode, bytes, 0)) return 0;
        for (word adds = 32; adds <= 512; adds *= 4)
            if (!measure(mode, adds, 1)) return 0;
    }
    printf("Hold Shift for stress, Esc to stop.\n");
    word start = TickCount();
    uint8_t keys[16];
    do {
        GetKeys(keys);
        if (keys[7] & 1) {
            for (word pass = 1; pass <= 1000; ++pass) {
                if (pass % 16 == 1) printf("\033[H\033[2J");
                printf("Stress %lu / 1000\n", (unsigned long)pass);
                if (!verify(3, pass)) return 0;
                GetKeys(keys);
                if (keys[6] & 32) break;
            }
            break;
        }
    } while (TickCount() - start < 180);
    return 1;
}

static int diagnostic(void)
{
    LONGINT cpu, machine = 0, vm = 0;
    char line[160];
    printf("\033]0;Mac Cache Test\007");
    if (Gestalt(gestaltProcessorType, &cpu) || cpu != 4) {
        printf("Requires a 68030.\n");
        return 1;
    }
    Gestalt(gestaltMachineType, &machine);
    Gestalt(gestaltVMAttr, &vm);
    if (vm & gestaltVMPresent) {
        printf("Turn off virtual memory and restart.\n");
        return 1;
    }
    Ptr buffer = NewPtr(1048576 + 15);
    if (!buffer) {
        printf("Need 1 MB free in app partition. Increase Finder Get Info memory.\n");
        return 1;
    }
    ram = (word *)(((uintptr_t)buffer + 15) & ~(uintptr_t)15);
    char name[32];
    for (int n = 1; n <= 999; ++n) {
        sprintf(name, "Cache%03d.jsonl", n);
        FILE *previous = fopen(name, "r");
        if (!previous) {
            logfile = fopen(name, "w");
            break;
        }
        fclose(previous);
    }
    int original = set_mode(3);
    set_mode(original);
    sprintf(line, "{\"version\":1,\"machine\":%ld,\"original\":%d,\"base\":%lu}",
            (long)machine, original, (unsigned long)ram);
    record(line);
    int ok = run();
    record(ok ? "{\"result\":\"PASS\"}" : "{\"result\":\"FAIL\"}");
    if (logfile && fclose(logfile)) log_error = 1;
    DisposePtr(buffer);
    printf("%s   %s\n", ok ? "PASS" : "FAIL",
           logfile && !log_error ? name : "Log unavailable - copy app to writable disk.");
    return !ok;
}

int main(void)
{
    int result = diagnostic();
    printf("Press Return to quit.\n");
    getchar();
    return result;
}
