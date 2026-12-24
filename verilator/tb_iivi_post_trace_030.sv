// The overlay on Bender's 68030 through its IIvi adapter: the same program and
// checks as tb_iivi_post_trace_cpu.sv, and the interrupt row. Run from the
// root: verilator --binary --timing -Wno-fatal -Wno-lint -Wno-TIMESCALEMOD \
//   +define+IIVI_POST_TRACE=1 --Mdir <dir> --top-module tb_iivi_post_trace_030 \
//   rtl/cpu/mc68030/mc68030_pkg.sv rtl/cpu/mc68030/mc68030_[!pt]*.sv \
//   rtl/cpu/mc68030/mc68030_p[im]*.sv rtl/cpu/mc68030_*.sv \
//   rtl/iivi_post_trace.sv verilator/tb_iivi_post_trace_030.sv
module tb_iivi_post_trace_030;
	reg clk = 0, clk_cpu = 0, reset = 1;
	reg [2:0] ipl = 7;
	wire [31:0] addr, pc, d7, d6, a7, dout32;
	wire [15:0] opcode;
	wire [7:0] vector;
	wire [3:0] be;
	wire as_n, rw_n, trap, phi2_due;
	reg [15:0] mem [0:32767];
	wire [14:0] at = {addr[15:2], 1'b0};

	mc68030_iivi cpu (
		.clk, .clk_cpu, .reset, .phi1(!phi2_due), .phi2(phi2_due), .phi2_due,
		.addr, .as_n, .rw_n, .din(16'd0), .wide(1'b1), .be, .dout32,
		.din32({mem[at], mem[at | 15'd1]}), .dtack_n(as_n), .berr(1'b0),
		.cacheable(1'b1), .ipl, .vpa_n(1'b1), .fc(), .uds_n(), .lds_n(),
		.longword(), .dout(), .reset_n(), .E_PosClkEn(), .E_NegClkEn(), .vma_n(),
		.trace_pc(pc), .trace_opcode(opcode), .trace_d7(d7), .trace_d6(d6),
		.trace_a7(a7), .trace_trap(trap), .trace_vector(vector));

	iivi_post_trace #(.ROWS(7)) dut (
		.clk, .reset, .cpu_reset(1'b0), .pc, .d7, .d6, .a7, .addr,
		.opcode, .trapmake(trap), .interrupt(1'b0), .trap_vector(vector),
		.bus(16'd0), .card(32'd0), .sdram(32'd0), .counts(32'd0),
		.ce(1'b0), .de(1'b0), .vs_n(1'b1), .box(), .ink(), .failed());

	always #1 begin
		clk = !clk;
		if (clk) clk_cpu = !clk_cpu;
	end
	always @(negedge clk) if (!as_n && !rw_n) begin
		if (be[3]) mem[at][15:8] <= dout32[31:24];
		if (be[2]) mem[at][7:0] <= dout32[23:16];
		if (be[1]) mem[at | 15'd1][15:8] <= dout32[15:8];
		if (be[0]) mem[at | 15'd1][7:0] <= dout32[7:0];
	end

	integer start, i, taken, all, total = 0, at_jump = 0;
	reg trap_d;
	wire irq = vector == 8'h19;
	task check(input ok, input [8*12-1:0] what);
		if (!ok) begin
			$display("FAIL %0s, start %0d: exc %h %h %h n%0d, exit %h %h %h irqs %0d (%0d), jump %h, irq jump %h (%0d)",
			         what, start, dut.exc_pc, dut.exc_op, dut.exc_vec, dut.exc_cnt,
			         dut.exit_from, dut.exit_to, dut.exit_op, dut.irq_cnt, taken,
			         dut.exc_jump, dut.exc_ijump, all);
			$fatal(1);
		end
	endtask
	initial begin
		for (start = 0; start < 400; start = start + 1) begin
			for (i = 0; i < 32768; i = i + 1) mem[i] = 0;
			{mem[0], mem[1], mem[2], mem[3]} = 64'h0000f000_40801000;
			{mem['h10/2], mem['h12/2]} = 32'h40802100;  // illegal
			{mem['h28/2], mem['h2a/2]} = 32'h40802200;  // A-line
			{mem['h64/2], mem['h66/2]} = 32'h40802000;  // level 1
			// ROM: enable interrupts, enter RAM
			{mem['h1000/2], mem['h1002/2]} = 32'h46fc2000;
			{mem['h1004/2], mem['h1006/2], mem['h1008/2]} = 48'h4ef900004000;
			// ROM: interrupt handler with an A-trap and a call to RAM
			mem['h2000/2] = 16'ha000;
			{mem['h2002/2], mem['h2004/2], mem['h2006/2]} = 48'h4eb900003000;
			mem['h2008/2] = 16'h4e73;
			mem['h3000/2] = 16'h4e75;
			mem['h2100/2] = 16'h60fe;
			{mem['h2200/2], mem['h2202/2], mem['h2204/2]} = 48'h54af00024e73;
			// RAM: A-trap, loop, wild jump; the slide ends at $6000
			mem['h4000/2] = 16'ha000;
			{mem['h4002/2], mem['h4004/2]} = 32'h303c0008;
			{mem['h4006/2], mem['h4008/2]} = 32'h51c8fffe;
			{mem['h400a/2], mem['h400c/2], mem['h400e/2]} = 48'h4ef900005000;
			mem['h6000/2] = 16'h007f;
			reset = 1;
			ipl = 7;
			trap_d = 0;
			taken = 0;
			all = 0;
			repeat (40) @(posedge clk);
			reset = 0;
			i = 0;
			while (dut.exc_cnt == 0 && i < 60000) begin
				@(posedge clk);
				i = i + 1;
				if (i % 1500 == 200 + 3 * start) ipl = 6;
				if (addr[31:4] == 28'hfffffff && !cpu.cpu_as_n) ipl = 7;
				if (pc == 32'h4002 && dut.irq_cnt == 0 && !trap) taken = 0;
				if (!trap && trap_d && irq) begin
					total = total + 1;
					all = all + 1;
					if (dut.trap_pc[31:28] != 4) taken = taken + 1;
					if (dut.trap_pc == 32'h400a) at_jump = at_jump + 1;
				end
				trap_d = trap;
			end
			repeat (2) @(posedge clk);
			check(dut.exc_pc == 32'h6000 && dut.exc_op == 16'h007f &&
			      dut.exc_vec == 4 && dut.exc_cnt == 1, "fault");
			check(dut.exit_from == 32'h40802204 && dut.exit_to == 32'h4002 &&
			      dut.exit_op == 16'h4e73, "ROM exit");
			check(dut.exc_jump == {32'h400a, 32'h5000, 32'h4ef90000}, "last jump");
			check(dut.irq_cnt == taken && (taken == 0 || dut.irq_vec == 8'h19), "irq count");
			check(all == 0 ? dut.exc_ijump == 0 :
			      dut.exc_ijump == {32'h3000, 32'h40802008, 16'h4e75, all[7:0], 8'h19},
			      "irq row");
		end
		if (total < start || at_jump == 0) $fatal(1, "coverage %0d %0d", total, at_jump);
		$display("PASS: %0d runs, %0d interrupts, %0d on the wild jump", start, total, at_jump);
		$finish;
	end
endmodule
