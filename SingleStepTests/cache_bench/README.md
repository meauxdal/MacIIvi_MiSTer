# 68030 cache tests

Run `make` here with Retro68 (set RETRO68 to the toolchain directory),
CMake, hfsutils and Python 3. Both outputs are raw 800K HFS floppies.
Run `cc -O2 host_test.c -o build/host_test && build/host_test` after building
to check the data rings and portable memory patterns on the host.

## System 7

Turn off virtual memory and restart. Mount build/CacheTest.dsk, copy CacheTest
to a writable hard disk and launch it there. Allow 1.5 MiB for the app.
Hold left Shift at the end of the sweep for up to 1000 extra I+D checks.
Esc ends stress after the current round. The app restores cache enables
after each case and writes Cache001.jsonl, Cache002.jsonl, etc.

Copy the logs out and run `python3 compare.py Cache001.jsonl Cache002.jsonl`.
Keep the same OS, extensions, video and memory settings. Compare repeated runs
before drawing conclusions. Lower ticks are faster. Mode 0/1/2/3 means
off/I/D/I+D. Each data row times 262144 dependent indexed loads with masking
and loop overhead after one warm lap. Code rows time 1048576 additions with
different loop sizes. Ticks include interrupts and loop overhead.

Look for the data cost to rise above 256 bytes with D enabled. Compare I-only
to I+D to isolate D, and I-only to off for the code loops. The IIvx L2 stays
active independently of these switches. Look for a change above 32768 bytes
on IIvx with D off. The 32 MHz Performa 600 is the closest control.
PASS checks values and reported modes. It cannot prove hits or speed.

## Supervisor

Boot build/CacheBoot.dsk directly on a 68030 with 1 bpp boot video.
No System disk is required. This runs the shared memory and code checks at
12 CACR settings, including burst, write allocation, freeze and repeated
enable changes. It checks CACR readback and restores the original setting
between rows. Photograph the screen, eject the floppy and reset.
Failure columns are hexadecimal. Memory offsets are relative to $51000.
A hang leaves the active row marked RUN. No result is written to disk.
