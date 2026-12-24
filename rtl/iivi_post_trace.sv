module iivi_post_trace #(
	parameter ROWS = 6   // 7 adds the interrupt row
) (
	input clk, reset, cpu_reset,
	input [31:0] pc, d7, d6,
	input [31:0] addr,
	input [15:0] opcode,
	input trapmake, interrupt,
	input [31:0] a7,
	input [7:0] trap_vector,
	input [15:0] bus,
	input [31:0] card, sdram, counts,
	input ce, de, vs_n,
	output box, ink,
	output reg failed
);
	// Rows of three 32-bit words, sampled each vsync:
	//   PC      D7               D6
	//   ADDR    {stall, bus}     {opcode, peak stall}
	//   card    sdram            counts
	//   EPC     {EOP, n, vector} EADDR
	//   FROM    TO               {FOP, irqs, vector}
	//   JFROM   JTO              {JOP, in interrupt}
	//   IFROM   ITO              {IOP, n, vector}
	// stall: clk_sys cycles the current bus cycle (AS low) has lasted;
	// peak: the longest since reset. Both saturate at $FFFF.
	// Row 4 is the last exception (vectors 2-63) other than A-line and the
	// autovectors: PC, opcode and bus address when raised, and a count.
	// The ROM reports vectors 12-24 and 32-63 as system error 11.
	// Row 5 is the last step from ROM to RAM: the PCs either side, the ROM
	// opcode, and the count and vector of interrupts taken in RAM since.
	// Row 6 is the last taken jump before the row 4 fault. Zeroed RAM runs
	// as ORI.B #0,D0, so a wild jump slides far from its target before it
	// faults. Rows 5 and 6 ignore steps inside interrupts.
	// Row 7 is the last taken jump inside an interrupt before the row 4 fault,
	// the vector of that interrupt, and how many have been taken since reset,
	// from RAM or ROM. Nested interrupts count as part of the first.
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
	reg [31:0] last_pc;
	reg [15:0] last_op;
	wire step = pc != last_pc;
	always @(posedge clk) begin
		last_pc <= pc;
		if (step) last_op <= opcode;
	end

	// The kernel raises interrupt for IRQs, bus errors, address errors and
	// trace, and trapmake for the rest. The vector is valid as they fall.
	// A pending IRQ raises interrupt on the very edge trapmake falls.
	reg trapmake_d, interrupt_d;
	wire trap_start = (trapmake && !trapmake_d) || (interrupt && !interrupt_d);
	wire trap_done = (!trapmake && trapmake_d) || (!interrupt && interrupt_d);
	wire irq = trap_vector >= 25 && trap_vector <= 31;
	wire fault = trap_vector >= 2 && trap_vector <= 63 && trap_vector != 10 &&
	             !irq;
	reg [31:0] trap_pc, trap_addr, trap_sp, exc_pc, exc_addr;
	reg [15:0] trap_op, exc_op;
	reg [7:0] exc_vec, exc_cnt;
	reg [95:0] exc_jump, exc_ijump;
	reg in_irq;

	// An interrupt ends once its stack frame is gone, by RTE or by a handler
	// that resets SP (the ROM's timing loops). It may have hit a taken jump,
	// so measure that step from where it hit.
	reg [31:0] irq_pc, irq_sp;
	reg [15:0] irq_op;
	wire irq_end = a7 >= irq_sp;
	wire [31:0] from = in_irq ? irq_pc : last_pc;
	wire [15:0] from_op = in_irq ? irq_op : last_op;
	// The longest instruction is 22 bytes; other steps are taken jumps.
	wire [31:0] distance = pc - from;
	reg [31:0] exit_from, exit_to, jump_from, jump_to;
	reg [15:0] exit_op, jump_op;
	reg [7:0] irq_cnt, irq_vec;
	reg [95:0] ijump;
	reg [7:0] ivec, icnt;
	always @(posedge clk) begin
		trapmake_d <= trapmake;
		interrupt_d <= interrupt;
		if (trap_start) begin
			trap_pc <= pc;
			trap_op <= step ? opcode : last_op;
			trap_addr <= addr;
			trap_sp <= a7;
		end
		if (reset) begin
			exc_pc <= 0;
			exc_op <= 0;
			exc_vec <= 0;
			exc_addr <= 0;
			exc_cnt <= 0;
			exc_jump <= 0;
			exc_ijump <= 0;
		end else if (trap_done && fault) begin
			exc_pc <= trap_pc;
			exc_op <= trap_op;
			exc_vec <= trap_vector;
			exc_addr <= trap_addr;
			exc_jump <= {jump_from, jump_to, jump_op, 15'd0, in_irq};
			exc_ijump <= ijump;
			if (exc_cnt != 8'hff) exc_cnt <= exc_cnt + 1'd1;
		end
	end

	always @(posedge clk) begin
		if (reset || cpu_reset) begin
			in_irq <= 0;
			irq_cnt <= 0;
			irq_vec <= 0;
			if (reset) begin
				{exit_from, exit_to, exit_op} <= 0;
				{jump_from, jump_to, jump_op} <= 0;
			end
		end else if (trap_done && irq && !in_irq) begin
			in_irq <= 1;
			irq_pc <= trap_pc;
			irq_op <= trap_op;
			irq_sp <= trap_sp;
			if (trap_pc[31:28] != 4'h4) begin
				irq_vec <= trap_vector;
				if (irq_cnt != 8'hff) irq_cnt <= irq_cnt + 1'd1;
			end
		end else if (step && (!in_irq || irq_end)) begin
			in_irq <= 0;
			if (distance > 22) begin
				jump_from <= from;
				jump_to <= pc;
				jump_op <= from_op;
			end
			if (from[31:28] == 4'h4 && pc[31:28] != 4'h4) begin
				exit_from <= from;
				exit_to <= pc;
				exit_op <= from_op;
				irq_cnt <= 0;
				irq_vec <= 0;
			end
		end
	end

	generate if (ROWS > 6) begin : irq_row
		wire [31:0] istep = pc - last_pc;
		always @(posedge clk) begin
			if (reset) begin
				ijump <= 0;
				ivec <= 0;
				icnt <= 0;
			end else if (trap_done && irq && !in_irq) begin
				ivec <= trap_vector;
				icnt <= icnt + 1'd1;
			end else if (step && in_irq && !irq_end && istep > 22)
				ijump <= {last_pc, pc, last_op, icnt, ivec};
		end
	end else begin : no_irq_row
		initial {ijump, ivec, icnt} = 0;
	end endgenerate

	localparam TOP = 96 * ROWS - 1;
	reg [TOP:0] sample;
	wire [479:0] live = {addr, stall, bus, opcode, peak, card, sdram, counts,
	                     exc_pc, exc_op, exc_cnt, exc_vec, exc_addr,
	                     exit_from, exit_to, exit_op, irq_cnt, irq_vec, exc_jump};
	wire [575:0] all = {live, exc_ijump};
	wire [TOP-96:0] rows = all[575 -: TOP - 95];
	always @(posedge clk) begin
		if (reset) begin
			failed <= 0;
			prev_pc <= 0;
			sample <= 0;
		end else if (!cpu_reset && !failed) begin
			prev_pc <= pc;
			if (pc == 32'h40848dea || pc == 32'h40802310) begin
				sample <= {prev_pc, d7, d6, rows};
				failed <= 1;
			end else if (!vs_n) begin
				sample <= {pc, d7, d6, rows};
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

	// Rows from line 16, 16 lines each; groups of eight hex digits.
	assign box = de && y[10:7] == 0 && y[6:4] != 0 && y[6:4] <= ROWS &&
	             x >= 24 && x < 248;
	wire [4:0] col = x[7:3];
	wire [4:0] index = col < 12 ? 5'd27 - col :
	                   col < 21 ? 5'd28 - col : 5'd29 - col;
	wire [7:0] row_base = 8'(24 * ROWS) - {y[6:4], 4'd0} - {y[6:4], 3'd0};
	wire [3:0] digit = sample[{row_base + {3'd0, index}, 2'b00} +: 4];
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
