	// Level 1 interrupts for irq_loop.S, each a set number of clk after the
	// last one returned, so that they sweep the loop, the bus slots, refresh
	// and scanout. The program checks the frames; this checks the return.
	reg level1 = 0;
	always @* if (level1) force emu._cpuIPL = 3'b110; else force emu._cpuIPL = 3'b111;
	initial begin
		force emu.dataController.resetDelay = 20'd0;
	end
	function [31:0] mail(input [23:0] at);
		mail = {chip.mem[25'h380000 + {2'd0, at[23:1]}],
		        chip.mem[25'h380001 + {2'd0, at[23:1]}]};
	endfunction

	integer gap = 0, delay = 0, taken = 0, seen [0:15], phases = 0, k;
	integer hits [0:127];
	reg in_handler = 0, vec_d = 0;
	reg [31:0] pc_d = 0, last_loop = 0, from = 0;
	wire [31:0] pc = emu.cpu_exe_pc;
	wire in_loop = pc >= 32'h40814878 && pc < 32'h408148e0;
	wire iack = emu.fc7_iack && !emu._cpuAS;
	integer done = 0, stuck = 0, limit;
	initial begin
		for (k = 0; k < 128; k = k + 1) hits[k] = 0;
		if (!$value$plusargs("irqs=%d", limit)) limit = 66000;
	end
	function [2:0] place(input [31:0] at);
		case (at[7:0])
			8'h78: place = 0; 8'h7c: place = 1; 8'h7e: place = 2; 8'h80: place = 3;
			8'hc4: place = 4; 8'hc6: place = 5; 8'hca: place = 6; default: place = 7;
		endcase
	endfunction
	wire [6:0] spot = {emu.ac0.busCycle, emu.ac0.busPhase, place(last_loop)};
	always @(posedge c32) begin
		pc_d <= pc;
		if (iack) level1 <= 0;
		if (iack && !vec_d) begin
			taken <= taken + 1;
			from <= last_loop;
			hits[spot] <= hits[spot] + 1;
			in_handler <= 1;
		end
		vec_d <= iack;
		if (in_loop) last_loop <= pc;
		if (in_handler && pc != pc_d && in_loop) begin
			in_handler <= 0;
			gap <= (gap + 1) % 1009;
			delay <= 8 + gap;
		end else if (!in_handler && !level1) begin
			if (delay != 0) delay <= delay - 1;
			else if (in_loop && mail(24'h1008) != 0) level1 <= 1;
		end
		if (mail(24'h1004) != 0 && done == 0) begin
			$display("FAIL: check %0h, value %h, configuration %h, interrupt %0d, at %h",
				mail(24'h1004), mail(24'h1010), mail(24'h100c), taken, from);
			done <= 1;
		end
		if (emu.post_trace.exc_cnt != 0 && done == 0) begin
			$display("FAIL: exception vector %h at %h, configuration %h, interrupt %0d, after %h",
				emu.post_trace.exc_vec, emu.post_trace.exc_pc, mail(24'h100c), taken, from);
			done <= 1;
		end
		stuck <= (iack || done != 0 || !emu._cpuReset) ? 0 : stuck + 1;
		if (stuck == 2000000) begin
			$display("FAIL: no interrupt for 2M clocks, pc %h, configuration %h, interrupt %0d, after %h",
				pc, mail(24'h100c), taken, from);
			done <= 1;
		end
		if (in_handler && !in_loop && pc[31:12] != 20'h40800 && done == 0) begin
			$display("FAIL: resumed at %h, configuration %h, interrupt %0d, after %h",
				pc, mail(24'h100c), taken, from);
			done <= 1;
		end
		if (taken == limit && done == 0) begin
			phases = 0;
			for (k = 0; k < 128; k = k + 1) if (hits[k] != 0) phases = phases + 1;
			$display("PASS: %0d interrupts, %0d of 128 slot phase and loop position pairs, last configuration %h, SDRAM reads %0d, late lines %0d",
				taken, phases, mail(24'h100c), chip.reads, emu.scan_misses);
			for (k = 0; k < 16; k = k + 1)
				$display("  slot %0d phase %0d: %0d %0d %0d %0d %0d %0d %0d %0d", k / 4, k % 4,
					hits[8 * k + 0], hits[8 * k + 1], hits[8 * k + 2], hits[8 * k + 3],
					hits[8 * k + 4], hits[8 * k + 5], hits[8 * k + 6], hits[8 * k + 7]);
			done <= 1;
		end
		if (done != 0) done <= done + 1;
		if (done == 200) $finish;
	end
