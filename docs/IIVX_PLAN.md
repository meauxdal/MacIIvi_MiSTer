# Macintosh IIvx implementation plan

Target a third model in the MacIIvi core using the shared stock `boot0.rom` and VASP peripherals. A stock IIvx has a 31.3344 MHz 68030 and MC68882, a 15.6672 MHz VASP clock, and a 32 KiB motherboard cache. System software should report Gestalt machine type 48. The IIvi and Performa 600 should report 44 and 45, respectively. [Apple Developer Note, Chapters 1 and 2](https://leopard-adc.pepas.com/documentation/Hardware/Developer_Notes/Macintosh_CPUs-68K_Desktop/Mac_IIvx.pdf)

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

- Reserve `$A55A2015` for IIvx. The [stock ROM mapping](VASP_RETARGET.md#machine-variants-one-board-one-rom-three-personalities) gives Gestalt 45 for the P600 decoder's `$A55A2011`. Verify boot and machine and FPU types on the same clean System installation. Use [MAME maciivx](https://github.com/mamedev/mame/blob/master/src/mame/apple/maciivx.cpp) as a reference for the IIvx address map and ROM probe.
- Evaluate `MacSE30_MiSTer_db0` at `d3f03a8` for licensing and fit. Compare its TG68 CpID 1 handling and `rtl/se30_machine.v` bus wiring alongside `rtl/fpu/se30_fpu*.v`. Review `sim/cpfpu` and `sim/fpu` for reusable tests. Verify the ROM probe, operand formats, extended precision, rounding, exceptions and `FSAVE`/`FRESTORE`. Preserve missing-coprocessor behavior in the existing profiles. Enable the FPU by default for IIvx when its tests pass.

## 3. Model and fit the 32 KiB motherboard cache

- Use Apple and board evidence to establish address coverage, cache inhibit, fill and write policy, and reset behavior. Apple documents three CPU cycles for a ROM hit and eight for a miss, write-through RAM with eight-cycle writes, and no burst transfers or snooping. Implement this at the physical memory interface and verify interaction with the 68030's existing L1 caches and PMMU. Test RAM and ROM hits, conflicts, byte and word writes, overlay/reset, and cache-inhibited accesses to I/O and VRAM. Measure L2 cycle counts with L1 disabled and validate with L1 enabled. [Apple Developer Note, Chapter 1](https://leopard-adc.pepas.com/documentation/Hardware/Developer_Notes/Macintosh_CPUs-68K_Desktop/Mac_IIvx.pdf)
- The Dec 12 seed-5 fit used 40,728 of 41,910 ALMs and 536 of 553 M10Ks. Thirty-two KiB of data alone takes at least 26 M10Ks if stored entirely in block RAM, before tags and packing overhead. Measure the FPU and cache costs together. If needed for fit, require SDRAM-backed MDC video for IIvx once its timing and graphics checks pass.

## 4. Add and validate the model selection

- Keep the existing `Model` values on status bit 1 and keep selection reset-applied. Verify unused status bits and MiSTer menu encoding before choosing how to expose IIvx. Check `Changes pending`, Apply and old saved `.CFG` files. Bump the config version if an existing assignment must move. Add the matching Verilator selection and document the model when it is ready.
- Release gate: fit with timing closed on all valid CPU enables, verify cold and warm boots on MiSTer, and reach Finder on System 7.1 with Enabler 001 and System 7.5.5. Check Gestalt machine type 48, the 68882 probe and arithmetic, and cache timing and correctness. Smoke-test built-in and NuBus video, ADB, floppy, and SCSI/CD. Repeat the short ROM and board boot checks for IIvi and Performa 600 with their saved selections.
