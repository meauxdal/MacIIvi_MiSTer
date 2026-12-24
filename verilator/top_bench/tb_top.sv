// The real MacIIvi.sv and rtl/sdram.v against a pin-level SDRAM.
module tb_top (
	input c65, c32, c16, cvid,
	output [7:0] r, g, b, output ce, de, vs,
	output failed
);
	wire [15:0] dq;
	wire [12:0] a;
	wire [1:0] ba;
	wire cs_n, ras_n, cas_n, we_n, chip_oe;
	wire [15:0] chip_q;
	assign dq = chip_oe ? chip_q : 16'hzzzz;
	sdram_chip chip (.clk(c65), .cs_n(cs_n), .cmd({ras_n, cas_n, we_n}),
		.bank(ba), .addr(a), .din(dq), .dout(chip_q), .oe(chip_oe));

	emu emu (
		.CLK_50M(1'b0), .RESET(1'b0), .HPS_BUS(), .CLK_AUDIO(1'b0),
		.VGA_R(r), .VGA_G(g), .VGA_B(b), .CE_PIXEL(ce), .VGA_DE(de), .VGA_VS(vs),
		.HDMI_WIDTH(12'd1920), .HDMI_HEIGHT(12'd1080),
		.SDRAM_DQ(dq), .SDRAM_A(a), .SDRAM_BA(ba), .SDRAM_nCS(cs_n),
		.SDRAM_nRAS(ras_n), .SDRAM_nCAS(cas_n), .SDRAM_nWE(we_n),
		.UART_CTS(1'b0), .UART_RXD(1'b1), .UART_DSR(1'b0), .USER_IN(7'h7f),
		.SD_MISO(1'b0), .SD_CD(1'b0), .DDRAM_BUSY(1'b0), .DDRAM_DOUT(64'd0),
		.DDRAM_DOUT_READY(1'b0), .OSD_STATUS(1'b0));
	assign failed = emu.post_failed;

	// Progress: the PC once a frame, exceptions as the overlay latches them.
	reg [7:0] cnt_d = 0;
	integer frame = 0, irqs = 0, clks = 0;
	reg irq_d = 0;
	reg run_d = 0;
	always @(posedge c32) begin
		clks <= clks + 1;
		if (clks % 541667 == 541666) begin
			frame <= frame + 1;
			$display("F%0d clk %0d pc %h op %h irqs %0d reads %0d writes %0d bursts %0d refresh %0d",
				frame, clks, emu.cpu_exe_pc, emu.cpu_exe_opcode, irqs,
				chip.reads, chip.writes, chip.bursts, chip.refreshes);
		end
		run_d <= emu._cpuReset;
		if (run_d != emu._cpuReset)
			$display("CPU %s at clk %0d", run_d ? "held in reset" : "released", clks);
		irq_d <= emu.fc7_iack && !emu._cpuAS;
		if (emu.fc7_iack && !emu._cpuAS && !irq_d) irqs <= irqs + 1;
		cnt_d <= emu.post_trace.exc_cnt;
		if (cnt_d != emu.post_trace.exc_cnt)
			$display("EXC %0d: vector %h pc %h op %h addr %h | jump %h %h %h",
				emu.post_trace.exc_cnt, emu.post_trace.exc_vec, emu.post_trace.exc_pc,
				emu.post_trace.exc_op, emu.post_trace.exc_addr,
				emu.post_trace.exc_jump[95:64], emu.post_trace.exc_jump[63:32],
				emu.post_trace.exc_jump[31:0]);
	end

	// PMMU instructions: where the CPU goes on, and the first address it
	// fetches from afterwards.
	reg [31:0] mpc_d = 0;
	reg [15:0] mop_d = 0;
	reg as_d = 1, want = 0;
	integer pm = 0;
	always @(posedge c32) begin
		mpc_d <= emu.cpu_exe_pc;
		mop_d <= emu.cpu_exe_opcode;
		as_d <= emu._cpuAS;
		if (mpc_d != emu.cpu_exe_pc && mop_d[15:6] == 10'b1111000000 && pm < 80) begin
			$display("PMMU op %h at %h, next %h", mop_d, mpc_d, emu.cpu_exe_pc);
			pm <= pm + 1;
			want <= 1;
		end
		if (want && as_d && !emu._cpuAS && emu.cpuFC == 3'd6) begin
			$display("     fetch from physical %h", emu.tg68_a);
			want <= 0;
		end
	end

`ifdef IIVI_MC68030
	// CPU clocks from one RAM or ROM cycle to the next, back to back or not.
	integer apart [0:31];
	integer since = 0, m;
	reg wide_d = 0;
	initial for (m = 0; m < 32; m = m + 1) apart[m] = 0;
	always @(posedge c16) begin
		wide_d <= !emu._cpuAS && emu.cpu_wide;
		since <= since + 1;
		if (!emu._cpuAS && emu.cpu_wide && !wide_d) begin
			since <= 1;
			if (since < 32) apart[since] <= apart[since] + 1;
		end
	end
	final begin
		$write("RAM and ROM cycle spacing in CPU clocks:");
		for (m = 0; m < 16; m = m + 1) $write(" %0d:%0d", m, apart[m]);
		$display("");
	end
`endif

`ifdef IRQ_SWEEP
	`include "irq_sweep.svh"
`endif
endmodule
