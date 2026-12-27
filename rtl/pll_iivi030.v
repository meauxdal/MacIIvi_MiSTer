// The core's PLL (pll/pll_0002.v) with a third output for Bender's 68030:
// 16.25 MHz, half of clk_sys, rising with it. The inner instance names match
// pll.v's, so the clock names in the .sdc files hold for both.
`timescale 1ns/10ps
module pll_iivi030 (
	input  wire refclk,
	output wire outclk_0,   // 65 MHz
	output wire outclk_1,   // 32.5 MHz
	output wire outclk_2,   // 16.25 MHz
`ifdef IIVI_JMFB
	output wire outclk_3,   // 100 MHz, 8*24 video
`endif
	output wire locked
);
	pll_iivi030_pll_0002 pll_inst (
		.refclk   (refclk),
		.outclk_0 (outclk_0),
		.outclk_1 (outclk_1),
		.outclk_2 (outclk_2),
`ifdef IIVI_JMFB
		.outclk_3 (outclk_3),
`endif
		.locked   (locked)
	);
endmodule

// "pll_0002" in the name picks up the assignments in pll/pll_0002.qip.
module pll_iivi030_pll_0002 (
	input  wire refclk,
	output wire outclk_0,
	output wire outclk_1,
	output wire outclk_2,
`ifdef IIVI_JMFB
	output wire outclk_3,
`endif
	output wire locked
);
	altera_pll #(
		.fractional_vco_multiplier("true"),
		.reference_clock_frequency("50.0 MHz"),
		.operation_mode("direct"),
`ifdef IIVI_JMFB
		// All four divide exactly from a 1300 MHz VCO.
		.number_of_clocks(4),
		.output_clock_frequency3("100.000000 MHz"),
		.phase_shift3("0 ps"),
		.duty_cycle3(50),
`else
		.number_of_clocks(3),
`endif
		.output_clock_frequency0("65.000000 MHz"),
		.phase_shift0("0 ps"),
		.duty_cycle0(50),
		.output_clock_frequency1("32.500000 MHz"),
		.phase_shift1("0 ps"),
		.duty_cycle1(50),
		.output_clock_frequency2("16.250000 MHz"),
		.phase_shift2("0 ps"),
		.duty_cycle2(50),
		.pll_type("General"),
		.pll_subtype("General")
	) altera_pll_i (
		.rst      (1'b0),
`ifdef IIVI_JMFB
		.outclk   ({outclk_3, outclk_2, outclk_1, outclk_0}),
`else
		.outclk   ({outclk_2, outclk_1, outclk_0}),
`endif
		.locked   (locked),
		.fboutclk (),
		.fbclk    (1'b0),
		.refclk   (refclk)
	);
endmodule
