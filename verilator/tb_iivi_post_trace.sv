// iverilog -g2012 -o /tmp/post rtl/iivi_post_trace.sv verilator/tb_iivi_post_trace.sv && vvp /tmp/post
module tb_iivi_post_trace;
	reg clk = 0, reset = 1, cpu_reset = 0, ce = 1, de = 0, vs_n = 1;
	reg [31:0] pc = 0, d7 = 0, d6 = 0;
	reg [31:0] addr = 32'h13572468, card = 32'h24681357;
	reg [31:0] sdram = 32'h0badcafe, counts = 32'h11223344;
	reg [15:0] opcode = 16'h4e75, bus = 16'h1234;
	reg trapmake = 0, interrupt = 0;
	reg [31:0] a7 = 32'h003ff000;
	reg [7:0] trap_vector = 0;
	wire box, ink, failed;
	iivi_post_trace dut (.*);

	task tick;
		begin
			#1 clk = 1;
			#1 clk = 0;
		end
	endtask
	task step(input [31:0] to, input [15:0] op);
		begin
			pc = to;
			opcode = op;
			repeat (3) tick;
		end
	endtask
	// The kernel dispatches IRQs and bus errors on interrupt, the rest on
	// trapmake. The vector is valid from the falling edge.
	task trap(input [7:0] vector);
		begin
			if (vector == 2 || (vector >= 24 && vector <= 31)) interrupt = 1;
			else trapmake = 1;
			repeat (4) tick;
			{trapmake, interrupt} = 0;
			trap_vector = vector;
			repeat (2) tick;
		end
	endtask
	task irq(input [7:0] vector);
		begin
			trap(vector);
			a7 = a7 - 8;
		end
	endtask

	reg [575:0] expected;
	integer x, y, col, n, v, seen;
	initial begin
		tick;
		reset = 0;
		vs_n = 0;
		step(32'h408466bc, 16'h4e71);
		if (failed || dut.sample[575:480] !== {pc, d7, d6}) $fatal(1, "live");
		vs_n = 1;
		ce = 0;

		// The ROM's timing loops leave their handler by resetting SP.
		irq(8'h19);
		step(32'h40800866, 16'h4a29);
		if (!dut.in_irq) $fatal(1, "interrupt ended early");
		step(32'h4080086a, 16'h2e4b);
		a7 = a7 + 8;
		step(32'h4080086c, 16'h4ed2);
		if (dut.in_irq) $fatal(1, "interrupt exit without RTE missed");

		// The wild jump, then a VBL that runs a driver in RAM.
		step(32'h40801234, 16'h4e75);
		step(32'h00200000, 16'h0000);
		step(32'h00200010, 16'h0000);
		irq(8'h19);
		step(32'h40809000, 16'h4e90);
		step(32'h00012000, 16'h4e71);
		step(32'h40809002, 16'h4e73);
		a7 = a7 + 8;
		step(32'h00200014, 16'h0000);
		if (dut.in_irq) $fatal(1, "interrupt return missed");
		irq(8'h1a);
		step(32'h4080a000, 16'h4e73);
		a7 = a7 + 8;
		step(32'h00200018, 16'h0000);
		step(32'h003ff660, 16'h4ed0);
		step(32'h003ff668, 16'h007f);
		trap(8'h04);
		step(32'h40802826, 16'h4e71);
		trap(8'h0a);
		d7 = 32'h0f;
		d6 = 32'h03;
		pc = 32'h40802310;
		tick;
		expected = {32'h40802826, d7, d6, addr, 16'h0, bus, opcode, 16'h0,
		            card, sdram, counts, 32'h003ff668, 32'h007f0104, addr,
		            32'h40801234, 32'h00200000, 32'h4e75021a,
		            32'h00200018, 32'h003ff660, 32'h00000000};
		{pc, d7, d6} = 0;
		cpu_reset = 1;
		tick;
		cpu_reset = 0;
		ce = 1;
		vs_n = 0;
		tick;
		if (!failed || dut.sample !== expected)
			$fatal(1, "sample\n%h\n%h", dut.sample, expected);
		vs_n = 1;
		for (y = 0; y < 116; y = y + 1) begin
			de = 1;
			for (x = 0; x < 256; x = x + 1) begin
				ce = 0;
				tick;
				if (box !== (y >= 16 && y < 112 && x >= 24 && x < 248))
					$fatal(1, "box %d %d", x, y);
				if (box) begin
					col = (x - 32) / 8;
					n = col - col / 9;
					if (x < 32 || col % 9 == 8 || x >= 240 || x % 8 >= 6 ||
					    y % 16 < 2 || y % 16 >= 12) begin
						if (ink !== 0) $fatal(1, "spacing");
					end else begin
						if (dut.digit !== expected[575-96*(y/16-1)-4*n -: 4])
							$fatal(1, "row %d digit %d", y / 16, n);
						if (ink !== dut.glyph[14-3*((y%16-2)/2)-(x%8)/2]) $fatal(1, "pixel");
					end
				end
				ce = 1;
				tick;
			end
			de = 0;
			tick;
		end
		reset = 1;
		tick;
		if (failed || dut.sample !== 0) $fatal(1, "reset");
		reset = 0;
		seen = 0;
		for (v = 0; v < 256; v = v + 1) begin
			trap(v);
			if ((v >= 2 && v <= 9) || (v >= 11 && v <= 24) || (v >= 32 && v <= 63))
				seen = seen + 1;
			if (dut.exc_cnt !== seen) $fatal(1, "vector %d filter", v);
		end
		$display("PASS: sticky failure, fault, ROM exit and last jump across interrupts, 144 digits, reset, vector filter");
	end
endmodule
