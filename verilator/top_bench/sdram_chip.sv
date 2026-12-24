// One 64 MB SDR SDRAM at the pins, from vram_bench/sdram_model.sv with flat
// storage. It samples on clk's falling edge (sd_clk is inverted) and stops the
// run on a protocol error. mem is indexed by sdram.v's word address.
module sdram_chip (
	input clk, cs_n, input [2:0] cmd, input [1:0] bank, input [12:0] addr,
	input [15:0] din, output [15:0] dout, output oe
);
	localparam MRS = 3'b000, REFRESH = 3'b001, PRECHARGE = 3'b010,
	           ACTIVE = 3'b011, WRITE = 3'b100, READ = 3'b101;
	reg [15:0] mem [0:33554431] /* verilator public_flat_rd */;
	reg [12:0] row [0:3];
	reg [3:0] open = 0;
	integer n = 0, last_active [0:3], last_close [0:3];
	integer reads = 0, writes = 0, bursts = 0, refreshes = 0;
	reg [15:0] p0, p1, q;
	reg v0 = 0, v1 = 0, vq = 0;
	integer remaining = 0;
	reg [1:0] rb;
	reg [9:0] rc;
	assign dout = q;
	assign oe = vq;

	wire [12:0] cr = row[bank], br = row[rb];
	wire [24:0] ca = {addr[9], cr[12], addr[8], bank, cr[11:0], addr[7:0]};
	wire [24:0] cb = {rc[9], br[12], rc[8], rb, br[11:0], rc[7:0]};

	string f;
	integer fd, got, i, seed;
	initial begin
		for (i = 0; i < 4; i = i + 1) begin last_active[i] = -99; last_close[i] = -99; end
		if ($value$plusargs("fill=%d", seed)) begin
			// What another core leaves behind: runs of code-like junk.
			for (i = 0; i < 33554432; i = i + 1) mem[i] = 16'($urandom(seed + i));
			$display("SDRAM starts with random data, seed %0d", seed);
		end else
			for (i = 0; i < 33554432; i = i + 1) mem[i] = 0;
		if (!$value$plusargs("rom=%s", f)) f = "releases/boot0.rom";
		fd = $fopen(f, "rb");
		if (fd == 0) $fatal(1, "cannot open %s", f);
		got = $fread(mem, fd, 0, 524288);
		$fclose(fd);
	end

	always @(negedge clk) begin
		n <= n + 1;
		q <= p0; vq <= v0;
		p0 <= p1; v0 <= v1;
		v1 <= 0;
		if (remaining != 0) begin
			p1 <= mem[cb];
			v1 <= 1;
			rc[2:0] <= rc[2:0] + 3'd1;
			remaining <= remaining - 1;
		end
		if (!cs_n) case (cmd)
			PRECHARGE: begin
				if (!addr[10]) begin
					if (!open[bank] || n - last_active[bank] < 3) $fatal(1, "bad PRECHARGE");
					last_close[bank] <= n;
					open[bank] <= 0;
				end else open <= 0;
				if (remaining != 0 && (addr[10] || bank == rb)) begin
					remaining <= 0;
					v1 <= 0;
				end
			end
			REFRESH: begin
				if (open != 0) $fatal(1, "REFRESH with an open row");
				refreshes <= refreshes + 1;
			end
			ACTIVE: begin
				if (open[bank] || n - last_close[bank] < 2) $fatal(1, "bad ACTIVE");
				row[bank] <= addr;
				open[bank] <= 1;
				last_active[bank] <= n;
			end
			READ, WRITE: begin
				if (!open[bank] || n - last_active[bank] < 2) $fatal(1, "bad CAS");
				if (cmd == WRITE) begin
					if (vq || v0 || v1 || remaining != 0) $fatal(1, "WRITE during read data");
					if (!addr[11]) mem[ca][7:0] <= din[7:0];
					if (!addr[12]) mem[ca][15:8] <= din[15:8];
					writes <= writes + 1;
				end else begin
					p1 <= mem[ca];
					v1 <= 1;
					rb <= bank;
					rc <= {addr[9:3], addr[2:0] + 3'd1};
					remaining <= 7;
					reads <= reads + 1;
					if (addr[10]) bursts <= bursts + 1;
				end
				if (addr[10]) begin
					open[bank] <= 0;
					last_close[bank] <= n + (cmd == WRITE ? 2 : 7);
				end
			end
			default: ;
		endcase
	end
endmodule
