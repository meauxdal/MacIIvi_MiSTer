# Move IIvi video memory to SDRAM

Move the MDC 8*24 card's full 512 KiB to its existing SDRAM reservation. Replace the 308-M10K framebuffer with scanline buffers and match or improve the current build's graphics performance. The reclaimed block RAM makes room to investigate the IIvx L2 separately.

## Baseline and reference

- IIvi baseline is `dev` at `6809855`. The latest local December 11 fit report shows 40,745 ALMs and 536 M10Ks, of which 308 M10Ks are card VRAM. Record the exact RBF and configuration used for the performance baseline.
- The default build already backs onboard VRAM in SDRAM at word `$080000`, with its 1 MiB aperture mirrored through guest `$60000000-$6FFFFFFF`. The card's SDRAM reservation starts at word `$100000`. Preserve the slot E apertures, 512 KiB probe result, reset and ROM behavior, supported display modes, and existing SDRAM layout and module support.
- Donor checkout is `../MacLC475_MiSTer` at `958f71f`. Review `4a551d0` and `f66cc2c`, then use the current `rtl/vram_scan.sv`, `rtl/sdram_beat32.sv`, `rtl/sdram.sv`, `rtl/vram_rcache.sv`, and `tests/tb_vram_scan.sv`. The donor uses streaming 16-byte reads, deadline-based priority, and a CPU read cache that merges writes. The user reports that the LC475 SDRAM implementation beat its non-SDRAM baseline. The checked-in donor commit separately records 8 bpp SDRAM read-modify-write latency improving from 6.58 to 2.95 CPU clocks after streaming and caching, with no late lines or bad pixels in the bench.
- The previous IIvi port booted with a right-edge underrun. A later build wedged on a byte-write case because a release comparison omitted byte strobes. See [historical results](VRAM_1MB_OPTIONS.md). Use explicit transaction acceptance and completion in the new port. The current IIvi memory interface is 16 bits at 65 MHz, compared with the donor's 32-bit client bridge at 75 MHz.

## Phase 1 - Baseline and SDRAM transaction bench

1. Record the baseline RBF hash, profile, RAM size, monitor and depth. Record any available matched QuickDraw benchmark. Reuse the historical SDRAM device model from `1316d2b` and the LC475 scanout bench stimulus where they fit.
2. Build a bounded bench around current `rtl/sdram.v`. Capture CPU read and write completion, byte strobes, refresh, and the floppy and download slot boundaries. Cover back-to-back same-address writes to opposite byte lanes, immediate readback, and addresses on either side of row and chip boundaries. Check borrowed PMMU reads and cold initialization.
3. Use the results to pin down the scan request, acceptance, beat-valid and completion interfaces. Include an explicit refresh service bound even when all requesters stay busy.

**Exit:** the existing single-word path has a reproducible regression baseline and the bench can check a burst data stream and measure time to the line deadline. This phase can finish with targeted simulation.

Run `bash verilator/vram_bench/run.sh` from the repository root with Icarus Verilog. The bench drives the controller pins on the IIvi slot grid and models the download, legacy floppy and writable floppy accesses. It does not instantiate the top-level mux or disk state machines. The BL8 fixture exercises the device model and beat checker independently of the controller. The working-tree RBF used for baseline identification has SHA-256 `b32c92435fd26334a0a2a6665d8ed6f438898026cc5d3e8be8c3347941f7ca3d` (December 11, 7:19 p.m. Eastern fit). Guest settings, a matched QuickDraw score and exact source commit for that RBF remain unverified.

Phase 1 measured a 256-clock per-chip refresh gap with every fourth extra slot idle and no refresh during a 512-clock run with every slot occupied. A serialized 320-word read took 2,560 memory clocks with no competing accesses, 701 clocks past the 28.6 us budget. The fixture passed eight consecutive 16-bit beats.

## Phase 2 - Stream reads and arbitrate against the line deadline

Use a word address and ready/valid acceptance for each eight-word scan request. Hold valid and address until acceptance. Urgency may rise while a line is pending, including between the two bursts of an unaligned request. The controller returns ordered 16-bit beats with beat-valid and marks completion on the eighth beat. Legacy clients hold requests until `legacy_ready` and keep write data and strobes valid through CAS. Measure the deadline from the line request through the final beat. Enforce a maximum gap of 500 memory clocks (about 7.69 us) between refresh commands to each chip.

The bench runs both the board's fixed-slot configuration and the scan-enabled controller. The scan scheduler serves slack reads in idle slots and urgent reads ahead of legacy traffic, with room for a legacy access after two physical bursts. Refresh has first priority. A 320-word line took 653 memory clocks without contention. Across five bounded cases with held CPU, disk and download traffic, the worst fill took 1,798 clocks, with 61 clocks of margin. The longest per-chip refresh gap was 464 clocks. The cases include unaligned requests crossing row and chip boundaries.

Phase 2 left the board on BRAM scanout and fixed-slot SDRAM service. Its contention bench replays held legacy requests at the controller interface.

1. Port the LC475 sequential read mechanism into the IIvi controller, using eight consecutive 16-bit beats per 16-byte chunk. Retain single-beat masked writes and the existing completion contract for other clients. Split streams at row and chip boundaries, and preserve the IIvi's module addressing, DQM behavior and initialization sequence.
2. Serve video between other transactions while there is slack. When the buffered line is at risk, give video priority at transaction boundaries, with refresh still guaranteed. Hold competing requests through a stall and complete each accepted transaction once. Keep this path independently testable with the BRAM display active.
3. Run the Phase 1 regression plus scan bursts against saturated CPU traffic, refresh, and legacy and writable floppy traffic. For 640x480 at 8 bpp, budget 320 words each 28.6 us. At 65 MHz the payload alone takes about 4.9 us. Measure worst-case lead time to the swap using the actual request position and account for row starts and refresh.

**Exit:** zero corrupted data, lost or duplicate completions, or missed line deadlines in the bounded stress cases. Record maximum line-fill latency and the smallest margin. Finish Phases 1 and 2 before switching either display path.

## Phase 3 - Put the whole MDC card on SDRAM

1. Adapt the donor line buffer to the MDC scanout in `rtl/nubus/nubus_video_mdc824.sv`. Derive each request from the programmed base, stride, visible width and depth. Preserve byte order, CLUT, beam timing and VBL. Swap only to a completed line and count missed deadlines. Cover first-line startup, clipping at the 512 KiB boundary, and mode changes or reset with data in flight.
2. Route all card CPU accesses through its existing SDRAM reservation in `MacIIvi.sv` and mirror the backend in `verilator/sim.v`. Use byte-masked writes and actual controller completion in place of the card's byte-write read-modify-write and the tail's fixed wait. Preserve posted-write ordering, including immediate readback by the ROM's VRAM size probe. Keep the BRAM backend available for comparison until board qualification.
3. Compare rendered output against the BRAM path for both monitor sizes and 1/2/4/8 bpp. Include nonzero bases, padded strides, palette updates and concurrent CPU draws. Run the stock ROM early-boot gate on both profiles and check full size-probe behavior with the card declaration ROM.

**Exit:** matching static frames, correct write ordering and VRAM probe, and zero late lines under modeled contention. Compare resource mapping with the baseline when a fit is available.

The FPGA build now defaults to SDRAM with the full 1 MiB of the real card; define `IIVI_BRAM_VRAM` for the BRAM comparison build. For the SDRAM simulator, build with `make -C verilator SDRAM_VRAM=1` and select it with `SIM_EXE=verilator/obj_dir_sdram/Vemu bash verilator/check_models.sh`. The simulator models scan and card transactions against the shared RAM array. `bash verilator/vram_bench/run_mdc.sh` runs the pin-level comparison against BRAM with reserved disk slots and concurrent traffic. The SDRAM FPGA build exposes missed lines as the `VMIS` probe when `USE_DEBUG_PROBES` is defined.

Phase 3 matched 2,015,232 visible pixels across both monitor sizes and all four indexed depths. The pin-level bench observed zero late lines in the compared frames, 204 memory clocks of minimum line margin and 448 clocks of maximum per-chip refresh gap. The directed declaration-ROM checks selected 512 KiB and covered posted writes, byte masks and the top of the aperture. Both stock-ROM early-boot traces matched their frame-11 baselines. FPGA fit, timing and board behavior remain open.

## Phase 4 - Match or beat the BRAM build

1. Measure sequential reads and writes, mixed and random accesses, and QuickDraw read-modify-write with scanout active. Start with the LC475's four 16-byte lines, next-line prefetch, and byte-merge behavior across in-flight fills. Adapt to the IIvi's 16-bit CPU-side transactions and check that posted writes remain visible to subsequent CPU reads. Compare enabled and disabled to measure the cache's benefit and ALM cost.
2. Use matched settings on MiSTer. Cold-boot both profiles, compare QuickDraw or Speedometer graphics with the recorded BRAM RBF, and check concurrent display, floppy I/O, and SCSI/CD access. Check for edge artifacts, stale pixels and timing closure. Record two monitor modes, scanout misses, fit, and RBF hashes.
3. Make SDRAM the default once the display is clean, timing closes, graphics performance matches or exceeds baseline, and the M10K savings are confirmed. Use the resulting fit to budget the IIvx cache in a separate task.

**Exit:** qualified SDRAM default and a measured resource budget. Keep `sys/` upstream-owned. Use bounded simulations during implementation and hand full Quartus fits to the user unless explicitly requested.
