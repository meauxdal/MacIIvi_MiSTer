// The overlay on the real CPU kernel: a wild jump into zeroed RAM, with
// interrupts and an A-line trap on the way, at every interrupt phase.
// Run: verilator --binary --timing -Wno-fatal -Wno-lint -Wno-TIMESCALEMOD \
//   --Mdir /tmp/post_cpu --top-module tb_iivi_post_trace_cpu \
//   ./verilator/tb_iivi_post_trace_cpu.sv rtl/iivi_post_trace.sv \
//   rtl/tg68k/TG68KdotC_Kernel.v && /tmp/post_cpu/Vtb_iivi_post_trace_cpu
module tb_iivi_post_trace_cpu;
	reg clk = 0, reset = 1, ce = 0;
	reg [1:0] phase = 0;
	reg [2:0] ipl = 7;
	wire [31:0] addr, wide_pc, d7, d6, a7, vector;
	wire [15:0] dout, opcode;
	wire [1:0] busstate;
	wire [2:0] fc;
	wire nwr, nuds, nlds, trapmake, interrupt;
	reg [15:0] mem [0:32767];
	wire [15:0] din = fc == 7 ? 16'h0019 : mem[addr[15:1]];

	TG68KdotC_Kernel cpu (
		.clk, .nReset(!reset), .clkena_in(ce), .data_in(din), .beat_valid(1'b1),
		.IPL(ipl), .IPL_autovector(1'b0), .berr(1'b0), .CPU(2'b10),
		.addr_out(addr), .data_write(dout), .nWr(nwr), .nUDS(nuds),
		.nLDS(nlds), .busstate, .FC(fc), .debug_opcode(opcode),
		.debug_exe_PC(wide_pc), .debug_regfile_d7(d7),
		.debug_regfile_d6(d6), .debug_regfile_a7(a7),
		.debug_trapmake(trapmake), .debug_interrupt(interrupt),
		.debug_trap_vector(vector),
		.pmmu_walker_ack(1'b0), .pmmu_walker_data(32'd0),
		.pmmu_walker_berr(1'b0));

	iivi_post_trace dut (
		.clk, .reset, .cpu_reset(1'b0), .pc(wide_pc), .d7, .d6, .a7, .addr,
		.opcode, .trapmake, .interrupt, .trap_vector(vector[9:2]),
		.bus(16'd0), .card(32'd0), .sdram(32'd0), .counts(32'd0),
		.ce(1'b0), .de(1'b0), .vs_n(1'b1), .box(), .ink(), .failed());

	always #1 clk = !clk;
	always @(negedge clk) begin
		phase <= phase + 1'd1;
		ce <= phase == 3;
	end
	always @(posedge clk) if (ce && busstate == 3) begin
		if (!nuds) mem[addr[15:1]][15:8] <= dout[15:8];
		if (!nlds) mem[addr[15:1]][7:0] <= dout[7:0];
	end

	integer start, i, taken, total = 0, at_jump = 0;
	reg irq_d;
	task check(input ok, input [8*12-1:0] what);
		if (!ok) begin
			$display("FAIL %0s, start %0d: exc %h %h %h n%0d, exit %h %h %h irqs %0d (%0d), jump %h",
			         what, start, dut.exc_pc, dut.exc_op, dut.exc_vec, dut.exc_cnt,
			         dut.exit_from, dut.exit_to, dut.exit_op, dut.irq_cnt, taken,
			         dut.exc_jump);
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
			irq_d = 0;
			taken = 0;
			repeat (40) @(posedge clk);
			reset = 0;
			i = 0;
			while (dut.exc_cnt == 0 && i < 60000) begin
				@(posedge clk);
				i = i + 1;
				if (i % 1500 == 200 + 4 * start) ipl = 6;
				if (interrupt) ipl = 7;
				if (!interrupt && irq_d) begin
					total = total + 1;
					if (wide_pc[31:28] != 4) taken = taken + 1;
					if (wide_pc == 32'h400a) at_jump = at_jump + 1;
				end
				irq_d = interrupt;
				if (dut.exit_op == 16'h4ef9 && dut.irq_cnt == 0) taken = 0;
				if (wide_pc == 32'h4002 && dut.irq_cnt == 0 && !interrupt) taken = 0;
			end
			repeat (2) @(posedge clk);
			check(dut.exc_pc == 32'h6000 && dut.exc_op == 16'h007f &&
			      dut.exc_vec == 4 && dut.exc_cnt == 1, "fault");
			check(dut.exit_from == 32'h40802204 && dut.exit_to == 32'h4002 &&
			      dut.exit_op == 16'h4e73, "ROM exit");
			check(dut.exc_jump == {32'h400a, 32'h5000, 32'h4ef90000}, "last jump");
			check(dut.irq_cnt == taken && (taken == 0 || dut.irq_vec == 8'h19), "irq count");
		end
		if (total < start || at_jump == 0) $fatal(1, "coverage %0d %0d", total, at_jump);
		$display("PASS: %0d runs, %0d interrupts, %0d on the wild jump", start, total, at_jump);
		$finish;
	end
endmodule
