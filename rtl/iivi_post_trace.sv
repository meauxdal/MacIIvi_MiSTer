module iivi_post_trace (
	input clk, reset, cpu_reset,
	input [31:0] pc, d7, d6,
	input [31:0] addr,
	input [15:0] opcode,
	input [15:0] bus,
	input [31:0] card, sdram, counts,
	input ce, de, vs_n,
	output box, ink,
	output reg failed
);
	// Three rows of three 32-bit words, sampled each vsync:
	//   PC      D7               D6
	//   ADDR    {stall, bus}     {opcode, peak stall}
	//   card    sdram            counts
	// stall: clk_sys cycles the current bus cycle (AS low) has lasted;
	// peak: the longest since reset. Both saturate at $FFFF.
	// ROM $4957EB49: POST failure ($48DEA, test in D7, detail in D6) or Sad
	// Mac entry ($2310; from $2826 on SysError, D6 = DSErrCode).
	// Keep the first failure across Egret retries until a system reset.
	wire as = bus[15];
	reg [15:0] stall, peak;
	always @(posedge clk) begin
		if (!as)
			stall <= 0;
		else if (stall != 16'hffff)
			stall <= stall + 1'd1;
		if (reset)
			peak <= 0;
		else if (stall > peak)
			peak <= stall;
	end

	reg [31:0] prev_pc;
	reg [287:0] sample;
	wire [191:0] live = {addr, stall, bus, opcode, peak, card, sdram, counts};
	always @(posedge clk) begin
		if (reset) begin
			failed <= 0;
			prev_pc <= 0;
			sample <= 0;
		end else if (!cpu_reset && !failed) begin
			prev_pc <= pc;
			if (pc == 32'h40848dea || pc == 32'h40802310) begin
				sample <= {prev_pc, d7, d6, live};
				failed <= 1;
			end else if (!vs_n) begin
				sample <= {pc, d7, d6, live};
			end
		end
	end

	reg [10:0] x, y;
	reg last_de;
	always @(posedge clk) begin
		if (reset || !vs_n) begin
			x <= 0;
			y <= 0;
			last_de <= 0;
		end else if (ce) begin
			last_de <= de;
			x <= de ? x + 1'd1 : 11'd0;
			if (last_de && !de) y <= y + 1'd1;
		end
	end

	// Rows at lines 16-63, 16 lines each; groups of eight hex digits.
	assign box = de && y[10:6] == 0 && y[5:4] != 0 && x >= 24 && x < 248;
	wire [4:0] col = x[7:3];
	wire [4:0] index = col < 12 ? 5'd27 - col :
	                   col < 21 ? 5'd28 - col : 5'd29 - col;
	wire [6:0] row_base = y[5:4] == 1 ? 7'd48 : y[5:4] == 2 ? 7'd24 : 7'd0;
	wire [3:0] digit = sample[{row_base + {2'd0, index}, 2'b00} +: 4];
	reg [14:0] glyph;
	always @* begin
		case (digit)
			4'h0: glyph = 15'b111_101_101_101_111;
			4'h1: glyph = 15'b010_110_010_010_111;
			4'h2: glyph = 15'b111_001_111_100_111;
			4'h3: glyph = 15'b111_001_111_001_111;
			4'h4: glyph = 15'b101_101_111_001_001;
			4'h5: glyph = 15'b111_100_111_001_111;
			4'h6: glyph = 15'b111_100_111_101_111;
			4'h7: glyph = 15'b111_001_010_010_010;
			4'h8: glyph = 15'b111_101_111_101_111;
			4'h9: glyph = 15'b111_101_111_001_111;
			4'ha: glyph = 15'b111_101_111_101_101;
			4'hb: glyph = 15'b100_100_111_101_111;
			4'hc: glyph = 15'b111_100_100_100_111;
			4'hd: glyph = 15'b001_001_111_101_111;
			4'he: glyph = 15'b111_100_111_100_111;
			default: glyph = 15'b111_100_111_100_100;
		endcase
	end
	wire [3:0] row = {1'b0, y[3:1]} - 4'd1;
	assign ink = col >= 4 && col != 12 && col != 21 && col < 30 &&
	             row < 5 && x[2:1] != 3 &&
	             glyph[4'd14 - (row + (row << 1)) - x[2:1]];
endmodule
