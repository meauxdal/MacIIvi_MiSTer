# Macintosh IIvx implementation plan

The IIvx is its own project, `MacIIvx.qpf`, on the MacIIvi core with the shared stock `boot0.rom` and VASP peripherals. It takes the Performa 600's clocks (`IIVI_CPU32`) and adds the 68882 and its box ID (`IIVI_IIVX`). The cache is still to do. It has not been built in Quartus. A stock IIvx has a 31.3344 MHz 68030 and MC68882, a 15.6672 MHz VASP clock, and a 32 KiB motherboard cache. System software should report Gestalt machine type 48. The IIvi and Performa 600 should report 44 and 45, respectively. [Apple Developer Note, Chapters 1 and 2](https://leopard-adc.pepas.com/documentation/Hardware/Developer_Notes/Macintosh_CPUs-68K_Desktop/Mac_IIvx.pdf)

## 1. Qualify the shared 32 MHz path

**Since 2026-12-25** `MacPerforma600.qpf` runs Bender's 68030 at 32.5 MHz, through an adapter in `rtl/cpu/mc68030_iivi.sv` that repeats each bus cycle on the board's 16 MHz bus. The IIvx can start from it. The rest of this section is about the older TG68K CPU, which the model option in `MacIIvi.qpf` still uses for 32 MHz when `IIVI_MC68030` is off.

- In `rtl/tg68k/tg68k.v`, the Performa 600 enable can advance off-bus work on both phi phases. In `MacIIvi.sdc`, the kernel's two-cycle exception assumes phi1 spacing, so a normal timing report does not cover the Performa 600. Set `time_performa_600` to 1 there to time both models. Run targeted single-cycle TimeQuest reports on the existing fit and check which failing paths can launch and capture on consecutive enabled edges. Narrow exceptions to paths with proven spacing and close timing on paths that can run every cycle. A ROM trace can confirm reachability and behavior. TimeQuest must confirm timing.
- Check that the faster CPU keeps the existing bus cadence, including DTACK and BERR, PMMU walks, cache fills, SDRAM slots and peripheral clocks. The core currently uses a 32.5 MHz system clock with divided enables. Record that deviation from stock and assess the clock changes needed for closer timing separately.
- Reuse `verilator/check_models.sh` for the short IIvi and Performa 600 ROM comparison. The existing frame-11 baseline covers early ROM execution. A later board boot to Finder is a separate check.

### Single-cycle audit

Run `quartus_sta -t scripts/check_iivx_timing.tcl` on an existing fit. Inspect `scratch/iivx-sta/ends.txt` for negative setup slack and the detailed reports for path logic. A successful exit means the reports ran.

Dec 12 seed-5 slow corner, 30.763 ns period. Slack in ns from opcode registers. The last row uses a separate run with `no_loop` appended to the command. Exclusions expose alternate paths only.

| Excluded nets | Failing endpoints | Worst slack | To exec | To opcode | To decodeOPC |
|---|---:|---:|---:|---:|---:|
| None | 1875 | -11.745 | -3.498 | -3.496 | -1.258 |
| PMMU reg_rdat (115) | 1738 | -9.753 | -2.118 | -2.116 | +0.122 |
| Above plus set_Z_error (2) | 1738 | -9.753 | -1.990 | -1.988 | +0.250 |
| Feedback LUTs only (2) | 1851 | -11.745 | -2.824 | -2.822 | -0.584 |

The worst path runs from `micro_state.pmove_decode` to `regfile_shadow[2][29]`. Entry requires a non-idle next state, which prevents `setopcode`. On exit, the current PMOVE decode state also prevents it. Both edges clear `decodeOPC` on `clkena_lw`, blocking shadow capture on the following edge. This argument does not cover ordinary register writes or the alternate worst source `exec[88]` (opcEXTB).

Consecutive cache hits can advance opcode and decode one clock apart. The worst opcode paths traverse PMMU readback and `set_Z_error`. Stable RTL selects PMMU data for a current or upcoming PMOVE transfer, while only `div2` tests for zero. Even excluding both leaves a path through PMMU selection and ALU trap logic.

The `exec~6` / `Selector120~0` loop feeds back through `pmmu_dn_read_wait`, `exec[89]` (pmmu_rd) and PMOVE controls. In that state `set_exec(pmmu_rd)` tests itself before asserting itself. Dn reads already launch `set(pmmu_rd)` into registered `exec`. Test retirement using the registered bit alone, including memory transfers and non-read PMMU operations sharing the wait state, before refitting.

Dec 23: the loop is removed in RTL. The wait state now reads `pmmu_rd_carry`, a registered copy of `set_exec(pmmu_rd)`, as in danielb's SE/30 CPU, so the `no_loop` argument applies only to fits made before this change. `MacIIvi.sdc` no longer gives the PMMU and the other ungated kernel registers two periods. In the Dec 12 report above, 157 of the 1875 failing endpoints are PMMU registers (worst -4.237 ns) and 3 are ALU `Flags[7:5]` (worst -1.199 ns). These need one period in IIvi mode too, and the old exception hid them. Each endpoint lists only its worst path, so failures from the PMMU into the rest of the kernel are not counted.

## 2. Trace model detection and bring up the 68882

- The box ID is `$A55A2015`. `verilator/tb_model_id.sv` checks all three models against the [stock ROM's table](VASP_RETARGET.md#machine-variants-one-board-one-rom-three-personalities): Gestalt 44, 45 and 48. Use [MAME maciivx](https://github.com/mamedev/mame/blob/master/src/mame/apple/maciivx.cpp) as a reference for the IIvx address map and ROM probe.
- The FPU is the SE/30's 68882 (`rtl/fpu`, from MacIIci_MiSTer 6c2aaaf, GPL-2.0-or-later, with the two changes below), on the CPU's own pins inside `rtl/cpu/mc68030_iivi.sv`. Bender's was tried first (46a04c2) and replaced because it is slow. Register to register, from one command to the next with an `FNOP` between, in CPU clocks on `verilator/fpu_bench`:

| Instruction | SE/30's 68882 | Mac II's 68881 (Kitrinx) | Bender's 68882 |
|---|---:|---:|---:|
| FMOVE | 62 | 60 | 174 |
| FADD | 84 | 86 | 246 |
| FMUL | 98 | 100 | 2,134 |
| FDIV | 136 | 134 | 3,356 |
| FSQRT | 134 | 130 | 4,374 |
| FSINCOS | 480 | 458 | 10,672 |
| FETOX | 530 | 542 | 11,002 |
| FLOGN | 552 | 576 | 11,974 |

- `verilator/fpu_bench/run.sh` runs 52 FPU checks, the last of them the stock ROM's own FPU test at `$40847D32`, through our adapter on a 32-bit port, a 16-bit port, and with interrupts whose handler saves, uses and restores the FPU. The checks come from the IIfx and were corrected to the MC68881/68882 User's Manual where they expected Bender's FPU.
- Bender's CPU restarts an FPU instruction that an interrupt lands on while the FPU says busy. The 68030 should stack a mid-instruction frame and go back to polling (User's Manual, 6.2.5). Restarted, an `FADD` ran two or three times and gave a wrong sum. The IIfx has the same fault. The wrapper clears Interrupts Allowed in the busy reply, so interrupts wait for the instruction to end: a few hundred clocks, or up to 31,000 (1 ms) for an `FREM` of extreme operands. The proper fix is a format $9 frame in the CPU's microcode.
- The ROM's power-on FPU test (`$8D` in its table) logs a failure in PRAM and boots on, so a failing FPU shows no symptom. It found two faults in the SE/30's FPU, both fixed in `se30_fpu.v` and probably worth taking back to the other cores:
  - An `FSAVE` right behind an `FREM` saved it as not started. The ROM resets the FPU, restores that frame and expects the answer, so a real 68882 must have it under way. Now an instruction waiting for the idle APU starts before the save is latched. One queued behind a running instruction still waits, as exception handling needs.
  - `FMOVE` from the control registers did not report a pending exception. The manual (7.4.2.5) lists only arithmetic, store and conditional instructions, but the ROM expects it of `FMOVE.L FPSR,D1`. Worse, if a register move was held behind the trapping instruction, moves of the control registers hung for ever.
- Timing is the open question. The FPU runs on `clk_mem` with an enable every second edge, so its datapath has 30.8 ns and the rest of it 15.4 ns. The IIci gives them 40 and 20 ns. If it does not close, clock it from `clk_sys` instead: half speed, still about ten times faster than Bender's at a multiply.

## 3. Model and fit the 32 KiB motherboard cache

- Use Apple and board evidence to establish address coverage, cache inhibit, fill and write policy, and reset behavior. Apple documents three CPU cycles for a ROM hit and eight for a miss, write-through RAM with eight-cycle writes, and no burst transfers or snooping. Implement this at the physical memory interface and verify interaction with the 68030's existing L1 caches and PMMU. Test RAM and ROM hits, conflicts, byte and word writes, overlay/reset, and cache-inhibited accesses to I/O and VRAM. Measure L2 cycle counts with L1 disabled and validate with L1 enabled. [Apple Developer Note, Chapter 1](https://leopard-adc.pepas.com/documentation/Hardware/Developer_Notes/Macintosh_CPUs-68K_Desktop/Mac_IIvx.pdf)
- Fit estimate for the IIvx without the cache, about 39,500 of 41,910 ALMs (94 %): the Performa 600's 35,316 (2026-12-25, timing met), less 488 for the trace overlay and 1,220 for the CD tables moved from logic to 12 M10Ks, plus 5,863 for the FPU in the IIci's fit. `MacIIvx.qsf` also builds `dataController_top` for area, which should bring it down further. Block RAM is not short: 258 of 553 M10Ks in the Performa 600.
- The cache's 32 KiB of data takes at least 26 M10Ks before tags; the IIfx's takes 36.
- CD audio cannot simply be left out for room: its engine also serves the disc's table of contents.

## 4. Validate

- Release gate: fit with timing closed on all valid CPU enables, verify cold and warm boots on MiSTer, and reach Finder on System 7.1 with Enabler 001 and System 7.5.5. Check Gestalt machine type 48, the 68882 probe and arithmetic, and cache timing and correctness. Smoke-test built-in and NuBus video, ADB, floppy, and SCSI/CD. Repeat the short ROM and board boot checks for IIvi and Performa 600 with their saved selections.
