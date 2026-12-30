// The 68030's gated clocks, with the model switched at many points. From root:
//   iverilog -g2012 -DIIVI_BENCH -s tb_iivi_cpu_clocks -o <file> \
//     rtl/cpu/iivi_cpu_clocks.sv verilator/tb_iivi_cpu_clocks.sv && vvp <file>
`timescale 1ns/1ns
module tb_iivi_cpu_clocks;
	reg mem = 0, sys = 0, fast = 0, phi1 = 0;
	wire cpu, bus;
	integer q = 3, since = 0, switches = 0, bad = 0;
	integer n_cpu = 0, n_bus = 0;
	time t_mem = 0, t_sys = 0, t_cpu = 0, t_bus = 0;
	reg phi1_was = 0;

	iivi_cpu_clocks dut (.clk_mem(mem), .clk_sys(sys), .fast, .phi1,
		.clk_cpu(cpu), .clk_bus(bus));

	// One quarter of clk_sys is 8 ns: clk_mem is high for 8, clk_sys for 16.
	always #8 begin
		q = q + 1;
		mem = !q[0];
		sys = !q[1];
	end

	task check(input ok, input [8*24-1:0] what);
		if (!ok) begin bad = bad + 1; $display("FAIL %0s at %0t", what, $time); end
	endtask

	always @(posedge mem) t_mem = $time;
	always @(posedge sys) begin
		t_sys = $time;
		phi1_was = phi1;
		phi1 <= !phi1;
		since <= since + 1;
		if (since > 20 + switches % 7) begin
			fast <= !fast;
			since <= 0;
			switches <= switches + 1;
		end
	end
	always @(posedge cpu) begin
		t_cpu = $time;
		n_cpu = n_cpu + 1;
		#0 check(t_sys == $time, "clk_cpu edge");
		if (!fast && since > 3) check(phi1_was, "clk_cpu phase");
	end
	always @(posedge bus) begin
		t_bus = $time;
		n_bus = n_bus + 1;
		#0 check(t_mem == $time, "clk_bus edge");
		if (!fast && since > 3) check(t_sys == $time, "clk_bus phase");
	end
	always @(negedge cpu) if (t_cpu != 0) check($time - t_cpu == 16, "clk_cpu pulse");
	always @(negedge bus) if (t_bus != 0) check($time - t_bus == 8, "clk_bus pulse");

	// Rates over a settled stretch of each model
	integer c0, b0;
	task rate(input f, input integer c, input integer b);
		begin
			wait (fast == f && since == 5);
			c0 = n_cpu; b0 = n_bus;
			wait (since == 15);
			check(n_cpu - c0 == c && n_bus - b0 == b, "rate");
			$display("fast=%b: %0d clk_cpu, %0d clk_bus in 10 clk_sys", f, n_cpu - c0, n_bus - b0);
		end
	endtask
	initial begin
		rate(0, 5, 10);
		rate(1, 10, 20);
		rate(0, 5, 10);
		wait (switches == 200);
		if (bad != 0) $fatal(1, "%0d failures", bad);
		$display("PASS, %0d switches", switches);
		$finish;
	end
endmodule
