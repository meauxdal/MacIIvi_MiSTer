# MacIIvi project timing constraints (read after sys/sys_top.sdc).
#
# ----------------------------------------------------------------------------
# TG68 kernel multicycle — REQUIRED for reliable timing closure.
# ----------------------------------------------------------------------------
# IIvi advances the kernel on phi1 only, at least two clk_sys edges apart.
# TODO: Audit this exception for Performa 600. Its off-bus and cache-hit
# beats can also advance on phi2, allowing consecutive clk_sys updates.
# Keep wrapper state and external bus paths outside this exception.
set_multicycle_path -setup -end 2 -from [get_keepers {*TG68KdotC_Kernel*}] -to [get_keepers {*TG68KdotC_Kernel*}]
set_multicycle_path -hold  -end 1 -from [get_keepers {*TG68KdotC_Kernel*}] -to [get_keepers {*TG68KdotC_Kernel*}]

# ----------------------------------------------------------------------------
# CPU write-data -> SDRAM capture multicycle (clk_sys 32.5MHz -> clk_mem 65MHz).
# ----------------------------------------------------------------------------
# The wrapper asserts AS in state 1 and write strobes in state 3.
# The kernel holds write data through the bus cycle, including DTACK waits.
# SDRAM accepts the write at STATE_CMD_START and samples din two clk_mem
# edges later at STATE_CMD_CONT. Only kernel data gets the extra period.
# Keep other bus masters, mux selects and sd_drive_en single-cycle.
set cpu_write_sources [get_keepers {*TG68KdotC_Kernel*}]
set sdram_write_data [get_keepers {*sdram:sdram|sd_drive[*]*}]
set_multicycle_path -setup -end 2 -from $cpu_write_sources -to $sdram_write_data
set_multicycle_path -hold  -end 1 -from $cpu_write_sources -to $sdram_write_data

# ----------------------------------------------------------------------------
# Peripheral (VPA) read-data register — SCSI read-path fit-stabilization.
# ----------------------------------------------------------------------------
# periph_din_reg (MacIIvi.sv) captures the peripheral read mux (dataControllerDataOut)
# one clk_sys stage before the CPU samples it on VPA/6800 cycles. Its deepest input
# cone is the SCSI CSR's scsi_bsy bit (scsi.v phase -> |target_bsy -> CSR -> far
# route -> 7-way mux) — historically THE fit-sensitive net (bit6/scsi_bsy read
# wrong while shallow bit1/scsi_sel read right) behind dice-roll SCSI boots and
# the #3 cold-boot spontaneous reboot (docs/handoff_cold_boot_reboot_2026-06-15.md).
#
# Peripheral reads are E-paced: the wrapper stalls at s_state 4 for xVma (near
# E-fall) and latches read data at s_state 6, ALWAYS >= 5 clk_sys after the
# address/select settle (rtl/tg68k/tg68k.v:277,288,308). So the cone into
# periph_din_reg genuinely has multiple clk_sys to resolve, not one. Credit a
# CONSERVATIVE 2x (61.6 ns @ 32.5 MHz) — well inside the >=5-cycle window — so
# STA reports the real margin instead of over-constraining this E-paced read to
# a single 30.8 ns period (the "STA passes but HW fails" trap). periph_din_reg
# is only CONSUMED during VPA reads, when its input is held stable by the CPU;
# its fan-OUT (-> tg68_din_r, near the CPU) stays a normal single-cycle path and
# is deliberately NOT relaxed. (Ported from MacLC 0c8844b; supersedes the earlier
# constraint-only relaxation `-from {*ncr5380*} -to {*tg68_din_r*}` — with the
# register in place, all remaining direct paths into the CPU din latch must
# close single-cycle.)
set_multicycle_path -setup -end 2 -to [get_keepers {*periph_din_reg*}]
set_multicycle_path -hold  -end 1 -to [get_keepers {*periph_din_reg*}]

# ----------------------------------------------------------------------------
# Pixel-clock domain (pll_video) CDC — false-path the 2FF synchronizer heads.
# ----------------------------------------------------------------------------
# The V8 scanout runs on clk_vid (pll_video, reconfigured 25.175/15.664/58.742
# MHz). sys_top.sdc decouples every clock domain with set_clock_groups, but
# its core-PLL pattern (*|pll|pll_inst|...) matches only the MAIN pll — the
# pll_video clock landed in NO group, so every framework path touching
# CLK_VIDEO (ascal video-in, OSD, HDMI transfer) was timed against unrelated
# domains: design-wide false violations (worst -27.9 ns, clk_sys TNS -89k).
# Declare it asynchronous to everything else, exactly like pll_hdmi/pll_audio.
#
# The deliberate clk_sys<->clk_vid crossings this blesses are all safe by
# construction: (a) dual-clock M10Ks (vram_bram framebuffer, ariel palette —
# no timed cross-port arc), (b) 2FF *_meta synchronizers (config into the
# video module, video-domain reset, VBL/HBL back into clk_sys), and (c) the
# quasi-static words_per_line bus into addrController's VRAM write packing —
# incoherent only across a monitor/depth change, when the guest redraws the
# whole screen anyway.
set_clock_groups -asynchronous -group [get_clocks {emu|pllv|*|divclk}]

# Belt-and-braces documentation of the synchronizer heads (redundant with the
# clock group above, harmless).
set_false_path -to [get_keepers {*vmode_meta* *monid_meta* *tbyp_meta* *tsel_meta*}]
set_false_path -to [get_keepers {*vidrst_meta* *vbl_meta* *hbl_meta*}]

# HDMI-scaler closure margin (2026-08-08): the pll_hdmi divclk domain is the
# core's documented knife-edge — seed sweeps land between roughly -0.2 and
# +0.2 ns on it while every Mac-side domain holds >= +2. Pad its intra-domain
# setup uncertainty by 50 ps so a sweep only ever accepts a seed with real
# margin: a "met" report here means met by more than temperature/aging luck.
# (-add stacks on top of derive_clock_uncertainty's jitter numbers.)
set_clock_uncertainty -add -setup \
    -from [get_clocks {pll_hdmi|pll_hdmi_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk}] \
    -to   [get_clocks {pll_hdmi|pll_hdmi_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk}] \
    0.050
