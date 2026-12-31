# MacIIvi project timing constraints (read after sys/sys_top.sdc).
#
# ----------------------------------------------------------------------------
# TG68 kernel multicycle — REQUIRED for reliable timing closure.
# ----------------------------------------------------------------------------
# IIvi mode advances the kernel on phi1 only, two clk_sys edges apart, so
# paths between registers gated by clkena_in/clkena_lw have two periods.
# The registers below are NOT gated and get one period, both as source and
# as destination:
#   TG68K_PMMU_030          no clock enable anywhere in it
#   pmmu_rd_carry           samples set_exec(pmmu_rd) on every clock
#   fmt_err_*               debug latch, no clock enable
#   pmmu_fault_was_cleared  set from the PMMU while clkena_lw is low
#   ALU Flags[7:5]          cleared one clock after exec(to_CCR) rises
# Keep wrapper state and external bus paths outside this exception.
#
# PERFORMA 600 IS NOT COVERED. With cpu_turbo on, off-bus and cache-hit beats
# also advance on phi2, so gated registers can change on consecutive clocks
# and really have one period. The model is an OSD choice in the same bitstream,
# so "timing met" with the exception on says nothing about that mode. Set
# time_performa_600 to 1 to drop the exception and time both modes honestly.
set time_performa_600 0

# None of this applies to Bender's 68030 (IIVI_MC68030), which gets no
# exceptions. Its registers run on clk_sys or on clk_cpu, half of clk_sys from
# the same PLL, so paths between the two have one clk_sys period.
set cpu_new   [get_keepers -nowarn {*mc68030_iivi:cpu030|*}]
set cpu_all   [get_keepers -nowarn {*TG68KdotC_Kernel:tg68k|*}]
set cpu_pmmu  [get_keepers -nowarn {*TG68KdotC_Kernel:tg68k|TG68K_PMMU_030:*}]
set cpu_carry [get_keepers -nowarn {*TG68KdotC_Kernel:tg68k|pmmu_rd_carry*}]
set cpu_free  [get_keepers -nowarn {*TG68KdotC_Kernel:tg68k|fmt_err_* *TG68KdotC_Kernel:tg68k|pmmu_fault_was_cleared* *TG68K_ALU:ALU|Flags[5]* *TG68K_ALU:ALU|Flags[6]* *TG68K_ALU:ALU|Flags[7]*}]
if {[get_collection_size $cpu_new] > 0} {
	post_message -type info "MacIIvi.sdc: 68030 timed without exceptions"
} elseif {[get_collection_size $cpu_all] == 0 || [get_collection_size $cpu_pmmu] == 0 || [get_collection_size $cpu_carry] == 0} {
	post_message -type error "MacIIvi.sdc: CPU, PMMU or pmmu_rd_carry registers not found; no CPU exceptions applied"
} else {
	set cpu_gated [remove_from_collection $cpu_all $cpu_pmmu]
	set cpu_gated [remove_from_collection $cpu_gated $cpu_carry]
	set cpu_gated [remove_from_collection $cpu_gated $cpu_free]
	if {$time_performa_600} {
		post_message -type info "MacIIvi.sdc: kernel timed at one period (IIvi and Performa 600)"
	} else {
		post_message -type critical_warning "MacIIvi.sdc: kernel has a two-period exception; Performa 600 mode is not covered by this timing"
		set_multicycle_path -setup -end 2 -from $cpu_gated -to $cpu_gated
		set_multicycle_path -hold  -end 1 -from $cpu_gated -to $cpu_gated
	}

	# ------------------------------------------------------------------------
	# CPU write-data -> SDRAM capture (clk_sys 32.5MHz -> clk_mem 65MHz).
	# ------------------------------------------------------------------------
	# The wrapper asserts AS in state 1 and write strobes in state 3.
	# The kernel holds write data through the bus cycle, including DTACK waits.
	# SDRAM accepts the write at STATE_CMD_START and samples din two clk_mem
	# edges later at STATE_CMD_CONT. Only kernel data gets the extra period.
	# This holds in Performa 600 mode too: a bus cycle still starts on phi1.
	# From the PMMU only mem_wdat qualifies. It is the walker's descriptor
	# write data, loaded with mem_req and held until mem_ack, and the wrapper
	# starts the bus cycle after that. No other ungated register gets it.
	# Keep other bus masters, mux selects and sd_drive_en single-cycle.
	set cpu_write_sources [add_to_collection $cpu_gated [get_keepers {*TG68KdotC_Kernel:tg68k|TG68K_PMMU_030:*|mem_wdat[*]*}]]
	set sdram_write_data [get_keepers {*sdram:sdram|sd_drive[*]*}]
	set_multicycle_path -setup -end 2 -from $cpu_write_sources -to $sdram_write_data
	set_multicycle_path -hold  -end 1 -from $cpu_write_sources -to $sdram_write_data
}

# ----------------------------------------------------------------------------
# The IIvi's direct bus in a build with both models (IIVI_MODEL_SELECT).
# ----------------------------------------------------------------------------
# The CPU's clocks are clk_mem and clk_sys through clock gates, so they are
# timed at the Performa 600's rates, and every IIvi edge is one of those edges.
# With the IIvi selected clk_bus has only the clk_mem edges shared with clk_sys,
# so its paths to and from clk_sys, and through the board back to the CPU, have
# a whole clk_sys period, as in MacIIvi.qpf. With the Performa 600 selected the
# direct bus carries nothing. Paths that end in clk_mem outside the CPU (SDRAM)
# or start there keep one clk_mem period.
set direct_out [get_nets -nowarn {emu|cpu030|*direct_out[*]}]
set direct_in  [get_nets -nowarn {emu|cpu030|*direct_in[*]}]
if {[get_collection_size [get_keepers -nowarn {*iivi_cpu_clocks:cpu_clocks|*}]] > 0} {
	if {[get_collection_size $direct_out] == 0 || [get_collection_size $direct_in] == 0} {
		post_message -type critical_warning "MacIIvi.sdc: direct bus nets not found; the IIvi's bus is timed at half its period"
	} else {
		post_message -type info "MacIIvi.sdc: direct bus nets: [get_collection_size $direct_out] out, [get_collection_size $direct_in] in"
		set ck_mem [get_clocks {emu|pll|pll_inst|altera_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk}]
		set ck_sys [get_clocks {emu|pll|pll_inst|altera_pll_i|general[1].gpll~PLL_OUTPUT_COUNTER|divclk}]
		# CPU to the board
		set_multicycle_path -setup -start 2 -from $ck_mem -through $direct_out -to $ck_sys
		set_multicycle_path -hold  -start 1 -from $ck_mem -through $direct_out -to $ck_sys
		# Board to the CPU
		set_multicycle_path -setup -end 2 -from $ck_sys -through $direct_in -to $ck_mem
		set_multicycle_path -hold  -end 1 -from $ck_sys -through $direct_in -to $ck_mem
		# Limit decoder round trips to the BIU. A clock-wide target
		# also shifts the hold edge on single-cycle SDRAM paths.
		set cpu_regs [get_keepers {*mc68030_iivi:cpu030|*}]
		set biu_regs [get_keepers {*mc68030_iivi:cpu030|*u_cache_biu|*}]
		set_multicycle_path -setup -end 2 -from $cpu_regs -through $direct_in -to $biu_regs
		set_multicycle_path -hold  -end 1 -from $cpu_regs -through $direct_in -to $biu_regs
	}
}

# ----------------------------------------------------------------------------
# The IIvx's 68882 (rtl/fpu): two clk_mem periods for its datapath.
# ----------------------------------------------------------------------------
# As in MacIIci.sdc. The FPU clock is every second clk_mem edge and its
# datapath registers change only there. The microcode address and the ROMs that
# take it also change on the edge between, so they keep one period.
set fpu_apu  [get_keepers -nowarn {*|se30_fpu_apu:apu|*}]
if {[get_collection_size $fpu_apu] > 0} {
	set fpu_urom  [get_keepers -nowarn {*|se30_fpu_apu:apu|altsyncram:urom_rtl_0|*}]
	set fpu_entry [get_keepers -nowarn {*|se30_fpu_apu:apu|altsyncram:entry_rtl_0|*}]
	if {[get_collection_size $fpu_urom] == 0 || [get_collection_size $fpu_entry] == 0} {
		post_message -type error "MacIIvi.sdc: FPU microcode ROMs not found; no FPU exceptions applied"
	} else {
		set fpu_data [remove_from_collection $fpu_apu $fpu_urom]
		set fpu_data [remove_from_collection $fpu_data $fpu_entry]
		set fpu_data [remove_from_collection $fpu_data [get_keepers -nowarn {*|se30_fpu_apu:apu|ua[*] *|se30_fpu_apu:apu|abort_l}]]
		set_multicycle_path -setup -end 2 -from $fpu_data -to $fpu_data
		set_multicycle_path -hold  -end 1 -from $fpu_data -to $fpu_data
	}
}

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
# is deliberately NOT relaxed. With IIVI_MC68030 the same cycles wait for an
# E count of 8 after VMA goes out at 3, 20 clk_sys, and every other read goes
# through cpu_din16 instead. (Ported from MacLC 0c8844b; supersedes the earlier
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
