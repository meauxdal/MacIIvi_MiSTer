// iivi_cpu_clocks.sv - the 68030's two clocks for either model, from clk_mem
// (65 MHz) and clk_sys (32.5 MHz) of one PLL.
//
// fast=1, the Performa 600: every edge passes, for 32.5 and 65 MHz.
// fast=0, the IIvi: every second edge passes, for 16.25 and 32.5 MHz.
//   clk_bus keeps the clk_mem edges that are also clk_sys edges.
//   clk_cpu keeps the clk_sys edges that end a phi1 period, so phi2 ends
//   halfway between two of them, as the CPU's bus states need.
//
// The gates take their enable while the clock is low, so a change of fast
// cannot cut a pulse short. Change it only while the CPU is in reset.

module iivi_cpu_clocks (
	input  wire clk_mem,
	input  wire clk_sys,
	input  wire fast,      // from a clk_sys register
	input  wire phi1,
	output wire clk_cpu,
	output wire clk_bus
);
	logic tog, tog_d, bus_en;
	initial {tog, tog_d, bus_en} = 3'b000;
	always @(posedge clk_sys) tog <= ~tog;
	always @(posedge clk_mem) begin
		tog_d  <= tog;
		bus_en <= fast || (tog != tog_d);
	end

	iivi_clock_gate gate_bus (.clk(clk_mem), .en(bus_en),       .gclk(clk_bus));
	iivi_clock_gate gate_cpu (.clk(clk_sys), .en(fast || phi1), .gclk(clk_cpu));
endmodule

module iivi_clock_gate (
	input  wire clk,
	input  wire en,
	output wire gclk
);
`ifdef IIVI_BENCH
	logic en_q = 1'b1;
	always @(negedge clk) en_q <= en;
	assign gclk = clk & en_q;
`else
	cyclonev_clkena #(
		.clock_type            ("Global Clock"),
		.ena_register_mode     ("falling edge"),
		.ena_register_power_up ("high"),
		.disable_mode          ("low")
	) gate (
		.inclk  (clk),
		.ena    (en),
		.outclk (gclk),
		.enaout ()
	);
`endif
endmodule
