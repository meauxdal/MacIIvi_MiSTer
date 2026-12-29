#include <assert.h>
#include <stdio.h>
#include "checks.h"

int main(void)
{
    static word ram[262144];
    Failure failure;
    for (word count = 16; count <= 262144; count *= 2) {
        ring(ram, count);
        word offset = 0;
        for (word i = 0; i < count; ++i) {
            assert(offset < count * 4 && !(offset & 3));
            offset = ram[offset / 4];
            assert((offset == 0) == (i + 1 == count));
        }
    }
    for (word i = 0; i <= 1000; ++i)
        assert(check_memory(ram, 0x68030 + i, &failure));
    puts("PASS: 15 rings, 1001 alias and scatter patterns");
}
