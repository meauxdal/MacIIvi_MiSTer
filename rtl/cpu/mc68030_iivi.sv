// mc68030_iivi.sv - Bender's 68030 on the IIvi's bus.
//
// Apple's note gives the IIvi 32-bit RAM and ROM at four clocks a longword
// and no bursts. The board sets wide for them: one bus cycle then moves
// up to four bytes, on din32, dout32 and be. Everything else is a 16-bit port
// on din, dout, uds_n and lds_n, as the TG68K wrapper had it.
//
// clk_cpu is half of clk, from the same PLL with its rising edges on clk's.
// The CPU's bus states change on every clk edge: AS falls and rises, and DTACK
// is sampled, on clk_cpu's falling edge, and read data is taken two clk edges
// after DTACK. phi1 and phi2 must alternate with phi2 high in the clk period
// that ends on clk_cpu's falling edge. phi2_due says when that is.

module mc68030_iivi (
	input  wire        clk,
	input  wire        clk_cpu,
	input  wire        reset,
	input  wire        phi1,
	input  wire        phi2,
	output wire        phi2_due,

	output wire [31:0] addr,
	output wire  [2:0] fc,
	output wire        as_n,
	output wire        uds_n,
	output wire        lds_n,
	output wire        rw_n,
	output wire        longword,   // this cycle is part of a 32-bit operand
	output wire [15:0] dout,
	input  wire [15:0] din,
	input  wire        wide,       // the addressed device is 32 bits wide
	output wire  [3:0] be,         // byte lanes D31-24 to D7-0
	output wire [31:0] dout32,
	input  wire [31:0] din32,
	input  wire        dtack_n,
	input  wire        berr,
	input  wire        cacheable,  // the addressed device may be cached
	input  wire  [2:0] ipl,
	output wire        reset_n,    // low while a RESET instruction runs

	// 6800-style cycles for the VIA and the other E-paced devices
	output wire        E_PosClkEn,
	output wire        E_NegClkEn,
	output wire        vma_n,
	input  wire        vpa_n

`ifdef IIVI_POST_TRACE
	,
	output wire [31:0] trace_pc,
	output wire [15:0] trace_opcode,
	output logic [31:0] trace_d7, trace_d6, trace_a7,
	output wire        trace_trap,       // falls when the handler starts
	output logic [7:0] trace_vector
`endif
);

	// ------------------------------------------------------------------
	// Clock phase
	// ------------------------------------------------------------------
	logic cpu_tog, cpu_tog_d;
	initial begin
		cpu_tog   = 1'b0;
		cpu_tog_d = 1'b0;
	end
	always @(posedge clk_cpu) cpu_tog   <= ~cpu_tog;
	always @(posedge clk)     cpu_tog_d <= cpu_tog;
	assign phi2_due = (cpu_tog != cpu_tog_d);

	logic       reset_q;
	logic [2:0] ipl_q;
	initial begin
		reset_q = 1'b1;
		ipl_q   = 3'b111;
	end
	always @(posedge clk_cpu) begin
		reset_q <= reset;
		ipl_q   <= reset ? 3'b111 : ipl;
	end

	// ------------------------------------------------------------------
	// CPU
	// ------------------------------------------------------------------
	wire [31:0] cpu_do;
	wire  [1:0] siz;
	wire        cpu_as_n, ocs_n, reset_oe;
	wire        cpu_space = (fc == 3'b111);
	wire        iack      = cpu_space && (addr[19:16] == 4'hF);
	wire        ready;

	// Nothing on the board answers CPU space, apart from interrupt
	// acknowledges. Those cycles end in a bus error here and never reach the
	// board, whose decoder ignores FC: the ROM's probes and FPU accesses would
	// otherwise land in RAM at $2xxxx.
	wire        no_device = cpu_space && !iack;
	assign as_n = cpu_as_n | no_device;

`ifdef IIVI_POST_TRACE
	wire        trace_exc, trace_dispatch, trace_we;
	wire  [4:0] trace_waddr;
	wire  [1:0] trace_wsize;
	wire [31:0] trace_wdata;
	mc68030_top_trace #(
`else
	mc68030_top #(
`endif
		.CPU_MODEL  (2)
	) cpu (
		.clk_80       (clk),
		.clk_40       (clk_cpu),
		.ce           (1'b1),
		.reset_n_i    (~reset_q),
		.reset_n_oe   (reset_oe),
		.a            (addr),
		.fc           (fc),
		.siz          (siz),
		.rw           (rw_n),
		.rmc_n        (),
		.as_n         (cpu_as_n),
		.ds_n         (),
		.dben_n       (),
		.ecs_n        (),
		.ocs_n        (ocs_n),
		.ciout_n      (),
		.cbreq_n      (),
		.bus_oe       (),
		.d_o          (cpu_do),
		.d_oe         (),
		.d_i          (wide ? din32 : {din, din}),
		.dsack0_n     (~(ready && wide)),   // DSACK1 alone: a 16-bit port
		.dsack1_n     (~ready),
		.sterm_n      (1'b1),
		.berr_n       (~(berr || (no_device && !cpu_as_n))),
		.halt_n       (1'b1),
		.avec_n       (~(iack && !cpu_as_n)),
		.ciin_n       (cacheable),
		.cback_n      (1'b1),
		.br_n         (1'b1),
		.bg_n         (),
		.bgack_n      (1'b1),
		.ipl_n        (ipl_q),
		.ipend_n      (),
		.cdis_n       (1'b1),
		.mmudis_n     (1'b1),
		.refill_n     (),
		.status_n     (),
		.snoop_we     (1'b0),          // nothing else writes Mac RAM
		.snoop_addr   (32'd0),
`ifdef IIVI_POST_TRACE
		.dbg_pc       (trace_pc),
		.trace_ir     (trace_opcode),
		.trace_exc    (trace_exc),
		.trace_dispatch (trace_dispatch),
		.trace_we     (trace_we),
		.trace_waddr  (trace_waddr),
		.trace_wsize  (trace_wsize),
		.trace_wdata  (trace_wdata),
`else
		.dbg_pc       (),
`endif
		.dbg_sr       (),
		.dbg_halted   (),
		.retire_valid (),
		.retire_pc    (),
		.retire_ir    (),
		.retire_sr    (),
		.retire_regs  ()
	);

	// ------------------------------------------------------------------
	// Strobes and data
	// ------------------------------------------------------------------
	// Write strobes go out with AS, ahead of the CPU's DS: sdram.v takes the
	// byte enables early in the slot. The data is already on the pins.
	assign uds_n    = as_n | addr[0];
	assign lds_n    = as_n | (~addr[0] & (siz == 2'b01));
	assign dout     = cpu_do[31:16];
	assign dout32   = cpu_do;
	assign reset_n  = ~reset_oe;

	// The first byte is at addr[1:0]; siz counts the rest (0 means four).
	wire [2:0] last_byte = {1'b0, addr[1:0]} + {1'b0, siz - 2'd1};
	assign be[3] = (addr[1:0] == 2'd0);
	assign be[2] = (addr[1:0] <= 2'd1) && (last_byte >= 3'd1);
	assign be[1] = (addr[1:0] <= 2'd2) && (last_byte >= 3'd2);
	assign be[0] = (last_byte >= 3'd3);

	// OCS marks an operand's first bus cycle, one clk before AS.
	logic long_q;
	initial long_q = 1'b0;
	always @(posedge clk) if (!ocs_n) long_q <= (siz == 2'b00);
	assign longword = long_q;

	// ------------------------------------------------------------------
	// E clock and VMA, one E count every four clk
	// ------------------------------------------------------------------
	logic [3:0] e_cnt;
	logic       e_en, vpa_q, vma_q, vpa_done;
	initial begin
		e_cnt    = 4'd0;
		e_en     = 1'b1;
		vpa_q    = 1'b1;
		vma_q    = 1'b1;
		vpa_done = 1'b0;
	end
	wire vpa_ready = !vma_q && !as_n && (e_cnt == 4'd8) && e_en && phi2;

	always @(posedge clk) begin
		if (reset) begin
			e_cnt    <= 4'd0;
			e_en     <= 1'b1;
			vpa_q    <= 1'b1;
			vma_q    <= 1'b1;
			vpa_done <= 1'b0;
		end else begin
			if (phi1) begin
				vpa_q <= vpa_n;
				e_en  <= !e_en;
			end
			if (phi2 && e_en) e_cnt <= (e_cnt == 4'd9) ? 4'd0 : e_cnt + 4'd1;

			if (as_n) begin
				vma_q    <= 1'b1;
				vpa_done <= 1'b0;
			end else begin
				if (phi2 && e_en && !vpa_q && (e_cnt == 4'd3)) vma_q <= 1'b0;
				if (vpa_ready) vpa_done <= 1'b1;
			end
		end
	end

	assign vma_n      = vma_q;
	assign E_PosClkEn = phi2 && e_en && (e_cnt == 4'd5);
	assign E_NegClkEn = phi2 && e_en && (e_cnt == 4'd9);

	// Interrupt acknowledges end on AVEC, not on E.
	assign ready = !as_n && !iack && (!dtack_n || vpa_ready || vpa_done);

`ifdef IIVI_POST_TRACE
	// ------------------------------------------------------------------
	// POST trace overlay: shadows of D6, D7, the interrupt stack pointer and
	// the vector offset, from the CPU's register writes
	// ------------------------------------------------------------------
	assign trace_trap = trace_exc && !trace_dispatch;
	wire [31:0] keep = (trace_wsize == 2'b01) ? 32'hFFFFFF00 :
	                   (trace_wsize == 2'b10) ? 32'hFFFF0000 : 32'd0;
	initial begin
		trace_d7     = 32'd0;
		trace_d6     = 32'd0;
		trace_a7     = 32'd0;
		trace_vector = 8'd0;
	end
	always @(posedge clk_cpu) if (reset_q) begin
		trace_vector <= 8'd0;   // the reset exception ends with no vector
	end else if (trace_we) begin
		if (trace_waddr == 5'd7)
			trace_d7 <= (trace_d7 & keep) | (trace_wdata & ~keep);
		if (trace_waddr == 5'd6)
			trace_d6 <= (trace_d6 & keep) | (trace_wdata & ~keep);
		if (trace_waddr == 5'd15 || trace_waddr == 5'd16)
			trace_a7 <= (trace_wsize == 2'b10) ?
			            {{16{trace_wdata[15]}}, trace_wdata[15:0]} : trace_wdata;
		if (trace_waddr == 5'd27)
			trace_vector <= trace_wdata[9:2];
	end
`endif

endmodule
