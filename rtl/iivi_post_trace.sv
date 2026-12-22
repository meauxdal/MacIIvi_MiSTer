module iivi_post_trace (
	input clk, reset, cpu_reset,
	input [31:0] pc, d7, d6,
	input [31:0] addr,
	input [15:0] opcode,
	input trapmake,
	input [7:0] trap_vector,
	input [15:0] bus,
	input [31:0] card, sdram, counts,
	input ce, de, vs_n,
	output box, ink,
	output reg failed
);
	// Five rows of three 32-bit words, sampled each vsync:
	//   PC      D7               D6
	//   ADDR    {stall, bus}     {opcode, peak stall}
	//   card    sdram            counts
	//   EPC     {EOP, n, vector} EADDR
	//   FROM    TO               {FOP, irqs, vector}
	// stall: clk_sys cycles the current bus cycle (AS low) has lasted;
	// peak: the longest since reset. Both saturate at $FFFF.
	// Row 4 is the last exception (vectors 2-63) other than A-line and the
	// autovectors: PC, opcode and bus address when raised, and a count.
	// The ROM reports vectors 12-24 and 32-63 as system error 11.
	// Row 5 is the last step from ROM to RAM: the PCs either side, the ROM
	// opcode, and the count and vector of interrupts taken in RAM since.
	// Zeroed RAM runs as ORI.B #0,D0, so a wild jump slides far from its
	// target before it faults. Steps inside those interrupts are ignored.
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
	// trapmake is held through the trap microcode; the vector register
	// settles while it is high, so qualify the exception at its end.
	reg trap_d;
	reg [31:0] trap_pc, trap_addr, exc_pc, exc_addr;
	reg [15:0] trap_op, exc_op;
	reg [7:0] trap_vec, exc_vec, exc_cnt;
	wire fault = trap_vec >= 2 && trap_vec <= 63 && trap_vec != 10 &&
	             !(trap_vec >= 25 && trap_vec <= 31);
	always @(posedge clk) begin
		trap_d <= trapmake;
		if (trapmake && !trap_d) begin
			trap_pc <= pc;
			trap_op <= opcode;
			trap_addr <= addr;
		end
		if (trapmake) trap_vec <= trap_vector;
		if (reset) begin
			exc_pc <= 0;
			exc_op <= 0;
			exc_vec <= 0;
			exc_addr <= 0;
			exc_cnt <= 0;
		end else if (!trapmake && trap_d && fault) begin
			exc_pc <= trap_pc;
			exc_op <= trap_op;
			exc_vec <= trap_vec;
			exc_addr <= trap_addr;
			if (exc_cnt != 8'hff) exc_cnt <= exc_cnt + 1'd1;
		end
	end

	wire in_rom = pc[31:28] == 4'h4;
	wire was_rom = prev_pc[31:28] == 4'h4;
	wire irq = trap_vec >= 24 && trap_vec <= 31;
	reg [31:0] exit_from, exit_to, irq_pc;
	reg [15:0] prev_op, exit_op;
	reg [7:0] irq_cnt, irq_vec;
	reg in_irq;
	// An interrupt returns near where it hit; a short branch may have run.
	wire [31:0] irq_dist = pc - irq_pc + 32'd128;
	wire irq_return = in_irq && irq_dist < 256;
	always @(posedge clk) begin
		prev_op <= opcode;
		if (reset || cpu_reset) begin
			in_irq <= 0;
			irq_cnt <= 0;
			irq_vec <= 0;
			if (reset) {exit_from, exit_to, exit_op} <= 0;
		end else if (!trapmake && trap_d && irq && !in_irq && trap_pc[31:28] != 4'h4) begin
			in_irq <= 1;
			irq_pc <= trap_pc;
			irq_vec <= trap_vec;
			if (irq_cnt != 8'hff) irq_cnt <= irq_cnt + 1'd1;
		end else if (was_rom && !in_rom) begin
			if (irq_return) in_irq <= 0;
			else if (!in_irq) begin
				exit_from <= prev_pc;
				exit_to <= pc;
				exit_op <= prev_op;
				irq_cnt <= 0;
				irq_vec <= 0;
			end
		end
	end

	reg [479:0] sample;
	wire [383:0] live = {addr, stall, bus, opcode, peak, card, sdram, counts,
	                     exc_pc, exc_op, exc_cnt, exc_vec, exc_addr,
	                     exit_from, exit_to, exit_op, irq_cnt, irq_vec};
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

	// Rows at lines 16-95, 16 lines each; groups of eight hex digits.
	assign box = de && y[10:7] == 0 && y[6:4] != 0 && y[6:4] <= 5 &&
	             x >= 24 && x < 248;
	wire [4:0] col = x[7:3];
	wire [4:0] index = col < 12 ? 5'd27 - col :
	                   col < 21 ? 5'd28 - col : 5'd29 - col;
	wire [6:0] row_base = 7'd120 - {y[6:4], 4'd0} - {y[6:4], 3'd0};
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
