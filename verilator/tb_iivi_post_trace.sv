// iverilog -g2012 -o /tmp/post rtl/iivi_post_trace.sv verilator/tb_iivi_post_trace.sv && vvp /tmp/post
module tb_iivi_post_trace;
	reg clk = 0, reset = 1, cpu_reset = 0, ce = 1, de = 0, vs_n = 1;
	reg [31:0] pc = 0, d7 = 0, d6 = 0;
	wire box, ink, failed;
	iivi_post_trace dut (.*);

	task tick;
		begin
			#1 clk = 1;
			#1 clk = 0;
		end
	endtask

	localparam [95:0] fault = 96'h408466bc_01234567_89abcdef;
	integer x, y, col, n;
	initial begin
		tick;
		reset = 0;
		vs_n = 0;
		pc = 32'h408466bc;
		tick;
		if (failed || dut.sample !== {pc, d7, d6}) $fatal(1, "live");
		vs_n = 1;
		ce = 0;
		tick;
		pc = 32'h40848dea;
		{d7,d6} = fault[63:0];
		tick;
		{pc,d7,d6} = 0;
		cpu_reset = 1;
		tick;
		cpu_reset = 0;
		ce = 1;
		vs_n = 0;
		tick;
		if (!failed || dut.sample !== fault) $fatal(1, "first failure lost");
		vs_n = 1;
		for (y = 0; y < 33; y = y + 1) begin
			de = 1;
			for (x = 0; x < 256; x = x + 1) begin
				ce = 0;
				tick;
				if (box !== (y >= 16 && y < 32 && x >= 24 && x < 248))
					$fatal(1, "box %d %d", x, y);
				if (box) begin
					col = (x - 32) / 8;
					n = col - col / 9;
					if (x < 32 || col % 9 == 8 || x >= 240 || x % 8 >= 6 || y < 18 || y >= 28) begin
						if (ink !== 0) $fatal(1, "spacing");
					end else begin
						if (dut.digit !== fault[95-4*n -: 4]) $fatal(1, "digit %d", n);
						if (ink !== dut.glyph[14-3*((y-18)/2)-(x%8)/2]) $fatal(1, "pixel");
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
		$display("PASS: live PC, sticky POST failure, 24 hex digits and reset");
	end
endmodule
