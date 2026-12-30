// mc68030_iivi.sv - Bender's 68030 on the IIvi's bus.
//
// Apple's note gives the IIvi 32-bit RAM and ROM at four clocks a longword
// and no bursts. The board sets wide for them: one bus cycle then moves
// up to four bytes, on din32, dout32 and be. Everything else is a 16-bit port
// on din, dout, uds_n and lds_n, as the TG68K wrapper had it.
//
// The CPU wants two clocks from one PLL, clk_cpu and clk_bus at twice its rate,
// rising together. Its bus states change on every clk_bus edge: AS falls and
// rises, and DTACK is sampled, on clk_cpu's falling edge, and read data is
// taken one clk_cpu after DTACK. clk is the board's 32.5 MHz.
//
// FAST=0, the IIvi: 16.25 and 32.5 MHz, so clk_bus is clk and the CPU's pins
// are the board's. phi1 and phi2 must alternate with phi2 high in the clk
// period that ends on clk_cpu's falling edge. phi2_due says when that is.
//
// FAST=1, the Performa 600: 32.5 and 65 MHz, so clk_cpu is clk. The board's
// bus still runs at 16 MHz, as VASP's does, so an adapter runs each cycle
// again in the board's time and holds the CPU until it is done.
//
// DUAL=1, both: turbo picks the Performa 600 and changes only in reset. The
// clocks come from iivi_cpu_clocks.sv, which follows the board's phases.
//
// FPU=1, the IIvx: the SE/30's 68882 as coprocessor 1, on the CPU's own pins
// and at its clock. Its cycles never reach the board.

// MacIIvx.qpf has no room for the overlay that MacIIvi.qsf can turn on.
`ifdef IIVI_NO_POST_TRACE
`undef IIVI_POST_TRACE
`endif

module mc68030_iivi #(
	parameter FAST = 0,
	parameter DUAL = 0,
	parameter FPU  = 0,
	parameter L2   = 0
) (
	input  wire        clk,
	input  wire        clk_cpu,
	input  wire        clk_bus,
	input  wire        reset,
	input  wire        turbo,      // DUAL only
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
	input  wire        overlay,
	input  wire [26:0] ram_size_bytes,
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
	generate if (FAST || DUAL) begin : g_phase
		assign phi2_due = phi2;   // any phase will do
	end else begin : g_phase
		logic cpu_tog, cpu_tog_d;
		initial begin
			cpu_tog   = 1'b0;
			cpu_tog_d = 1'b0;
		end
		always @(posedge clk_cpu) cpu_tog   <= ~cpu_tog;
		always @(posedge clk)     cpu_tog_d <= cpu_tog;
		assign phi2_due = (cpu_tog != cpu_tog_d);
	end endgenerate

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
	// The CPU's own pins
	wire [31:0] cpu_a, cpu_do;
	wire  [2:0] cpu_fc;
	wire  [1:0] cpu_siz;
	wire        cpu_rw_n, cpu_as_n, cpu_ds_n, ocs_n, reset_oe, cpu_ciout_n;
	wire [31:0] cpu_di;
	wire        cpu_dsack0_n, cpu_dsack1_n, cpu_berr_n, cpu_avec_n, cpu_ciin_n;
	wire        cpu_space = (cpu_fc == 3'b111);
	wire        cpu_iack  = cpu_space && (cpu_a[19:16] == 4'hF);
	wire        cpu_fpu   = (FPU != 0) && cpu_space && (cpu_a[19:13] == 7'b0010_001);

	// The board's bus, and its answer to the CPU
	wire  [1:0] siz;
	wire [31:0] bus_di;
	wire        bus_dsack0_n, bus_dsack1_n;
	wire [31:0] board_do;
	wire        iack = (fc == 3'b111) && (addr[19:16] == 4'hF);
	wire        ready;

	// Nothing on the board answers CPU space, apart from interrupt
	// acknowledges. Without an FPU those cycles end in a bus error here and
	// never reach the board, whose decoder ignores FC: the ROM's probes and FPU
	// accesses would otherwise land in RAM at $2xxxx.
	wire        no_device = cpu_space && !cpu_iack && !cpu_fpu;

`ifdef IIVI_POST_TRACE
	wire        trace_exc, trace_dispatch, trace_we;
	wire  [4:0] trace_waddr;
	wire  [1:0] trace_wsize;
	wire [31:0] trace_wdata;
	mc68030_top_trace #(
`else
	mc68030_top #(
`endif
		// LC II microcode preserves PMOVE prefetch and limits bit field I/O.
		.UCODE_HEX  ("rtl/cpu/mc68030_iivi_ucode.memh"),
		.CPU_MODEL  (2)
	) cpu (
		.clk_80       (clk_bus),
		.clk_40       (clk_cpu),
		.ce           (1'b1),
		.reset_n_i    (~reset_q),
		.reset_n_oe   (reset_oe),
		.a            (cpu_a),
		.fc           (cpu_fc),
		.siz          (cpu_siz),
		.rw           (cpu_rw_n),
		.rmc_n        (),
		.as_n         (cpu_as_n),
		.ds_n         (cpu_ds_n),
		.dben_n       (),
		.ecs_n        (),
		.ocs_n        (ocs_n),
		.ciout_n      (cpu_ciout_n),
		.cbreq_n      (),
		.bus_oe       (),
		.d_o          (cpu_do),
		.d_oe         (),
		.d_i          (cpu_di),
		.dsack0_n     (cpu_dsack0_n),      // DSACK1 alone: a 16-bit port
		.dsack1_n     (cpu_dsack1_n),
		.sterm_n      (1'b1),
		.berr_n       (cpu_berr_n),
		.halt_n       (1'b1),
		.avec_n       (cpu_avec_n),
		.ciin_n       (cpu_ciin_n),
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
	// FPU, reset with the board by a RESET instruction
	// ------------------------------------------------------------------
	wire [31:0] fpu_di;
	wire        fpu_dsack0_n, fpu_dsack1_n;
	generate if (FPU) begin : g_fpu
		// The FPU's clock edge is the clk_bus edge with fpu_ce high, the one
		// that is also clk_cpu's.
		logic fpu_reset, tog, tog_d, fpu_ce;
		initial begin
			fpu_reset = 1'b1;
			{tog, tog_d, fpu_ce} = 3'b000;
		end
		always @(posedge clk_cpu) begin
			fpu_reset <= reset | reset_oe;
			tog       <= ~tog;
		end
		always @(posedge clk_bus) begin
			tog_d  <= tog;
			fpu_ce <= (tog != tog_d);
		end
		se30_fpu #(
			.UROM_HEX  ("rtl/fpu/ucode/ucode.urom.hex"),
			.NROM_HEX  ("rtl/fpu/ucode/ucode.nrom.hex"),
			.ENTRY_HEX ("rtl/fpu/ucode/ucode.entry.hex"),
			.KROM_HEX  ("rtl/fpu/ucode/ucode.krom.hex"),
			.NSEL_HEX  ("rtl/fpu/ucode/ucode.nsel.hex"),
			.CVT_HEX   ("rtl/fpu/ucode/ucode.cvt.hex"),
			.CVSEL_HEX ("rtl/fpu/ucode/ucode.cvsel.hex"),
			.TADJ_HEX  ("rtl/fpu/ucode/ucode.tadj.hex")
		) fpu (
			.clk        (clk_bus),
			.ce         (fpu_ce),
			.reset      (fpu_reset),
			.cs         (cpu_fpu && !cpu_as_n && !cpu_ds_n),
			.rw         (cpu_rw_n),
			.a          (cpu_a[4:0]),
			.din        (cpu_do),
			.dout       (fpu_di),
			.dsack_n    ({fpu_dsack1_n, fpu_dsack0_n}),
			.dbg_exop   (),
			.dbg_clocks (),
			.dbg_err    (),
			.dbg_state  (),
			.dbg_busy   ()
		);
	end else begin : g_fpu
		assign fpu_di       = 32'd0;
		assign fpu_dsack0_n = 1'b1;
		assign fpu_dsack1_n = 1'b1;
	end endgenerate

	// The CPU would take an interrupt while the FPU says busy, but it then
	// starts the instruction over instead of going back to polling, and the FPU
	// runs it twice. Clear Interrupts Allowed in that reply, so the interrupt
	// waits for the end of the instruction.
	wire        fpu_busy    = (cpu_a[4:1] == 4'd0) && fpu_di[31] && (fpu_di[28:25] == 4'b0100);
	wire [31:0] fpu_reply   = fpu_di & ~{7'd0, fpu_busy, 24'd0};

	assign cpu_di       = cpu_fpu ? fpu_reply    : bus_di;
	assign cpu_dsack0_n = cpu_fpu ? fpu_dsack0_n : bus_dsack0_n;
	assign cpu_dsack1_n = cpu_fpu ? fpu_dsack1_n : bus_dsack1_n;

	// ------------------------------------------------------------------
	// CPU pins to board bus
	// ------------------------------------------------------------------
	generate if (FAST || DUAL) begin : g_bus
		// OCS marks an operand's first bus cycle, one clk_bus before AS.
		logic long_c;
		initial long_c = 1'b0;
		always @(posedge clk_bus) if (!ocs_n) long_c <= (cpu_siz == 2'b00);

		// The board's cycle, timed as the 16 MHz CPU's: AS falls on phi2, the
		// answer is sampled on each phi2 after that, and AS rises one phi2 after
		// the answer. The address is out before AS when there is time.
		logic [31:0] a_q, do_q;
		logic  [2:0] fc_q;
		logic  [1:0] siz_q;
		logic        rw_q, as_q, long_q;
		logic        old, ending, ack_next;   // old: this CPU cycle has been run
		// The answer to the CPU, held until its AS rises.
		logic        ack_q, wide_q, berr_q, avec_q, cache_q;
		logic [15:0] din_q;
		wire         l2_hit;
		wire [31:0]  l2_data;
		wire         wide_ack;
		wire         adapt = !DUAL || turbo;
		wire         request = adapt && !cpu_as_n && !old && !cpu_fpu && !l2_hit;

		if (L2) begin : g_l2
			logic [2:0] age = 0;
			logic       complete = 0;
			wire        raw_hit;
			wire        board_complete = !as_q && phi2 && !ending && ready && !berr && wide;

			always @(posedge clk) begin
				// The read latch may update on the same edge as the ACK.
				// The cache takes din32 on the next bus clock.
				complete <= board_complete;
				if (reset || cpu_as_n) age <= 0;
				else if (age != 6) age <= age + 1'b1;
			end

			iivx_cache cache (
				.clk(clk_bus), .reset(reset || reset_oe),
				.as_n(cpu_as_n), .addr(cpu_a), .fc(cpu_fc),
				.read_cycle(cpu_rw_n), .ciout_n(cpu_ciout_n),
				.overlay(overlay), .ram_size_bytes(ram_size_bytes),
				.hit(raw_hit), .data(l2_data),
				.board_complete(complete), .board_rdata(din32),
				.board_wdata(do_q), .board_be(be)
			);
			assign l2_hit = raw_hit && !old;
			// DSACK at age 6 gives an eight-clock CPU cycle.
			assign wide_ack = ack_q && age == 6;
		end else begin : g_no_l2
			assign l2_hit = 1'b0;
			assign l2_data = 32'd0;
			assign wide_ack = ack_q;
		end
		initial begin
			{a_q, do_q}                      = 64'd0;
			{fc_q, siz_q}                    = 5'd0;
			{rw_q, as_q}                     = 2'b11;
			{long_q, old, ending, ack_next}  = 4'd0;
			{ack_q, wide_q}                  = 2'd0;
			{berr_q, avec_q, cache_q}        = 3'd0;
			din_q                            = 16'd0;
		end

		always @(posedge clk) begin
			// one clk after a 16-bit port's answer, when its data is good
			ack_next <= 1'b0;
			if (ack_next) ack_q <= 1'b1;
			if (ending) din_q <= din;

			if (as_q) begin
				if (request && no_device) begin
					berr_q <= 1'b1;
					old    <= 1'b1;
				end else if (request) begin
					a_q    <= cpu_a;
					fc_q   <= cpu_fc;
					siz_q  <= cpu_siz;
					rw_q   <= cpu_rw_n;
					do_q   <= cpu_do;
					long_q <= long_c;
					if (phi2) begin
						as_q <= 1'b0;
						old  <= 1'b1;
					end
				end
			end else if (phi2) begin
				if (ending) begin
					as_q   <= 1'b1;
					ending <= 1'b0;
				end else if (berr || ready || iack) begin
					ending  <= 1'b1;
					berr_q  <= berr;
					avec_q  <= iack && !berr;
					wide_q  <= wide;
					cache_q <= cacheable;
					if (!berr && !iack) begin
						if (wide) ack_q    <= 1'b1;
						else      ack_next <= 1'b1;
					end
				end
			end

			if (cpu_as_n) begin
				old    <= 1'b0;
				ack_q  <= 1'b0;
				berr_q <= 1'b0;
				avec_q <= 1'b0;
			end
			if (reset) begin
				as_q     <= 1'b1;
				ending   <= 1'b0;
				ack_next <= 1'b0;
				ack_q    <= 1'b0;
				berr_q   <= 1'b0;
				avec_q   <= 1'b0;
				old      <= 1'b0;
			end
		end

		if (DUAL) begin : g_dual
			// The IIvi's direct bus. These paths have a whole clk, because
			// clk_bus then has only the edges it shares with clk. MacIIvi.sdc
			// finds them by the two kept names, so everything between the CPU
			// and the board in this mode must go through them.
			(* keep *) wire [73:0] direct_out;
			(* keep *) wire [36:0] direct_in;
			assign direct_out = {long_c, cpu_as_n | no_device | cpu_fpu,
			                     cpu_rw_n, cpu_siz, cpu_fc, cpu_a, cpu_do,
			                     no_device && !cpu_as_n, cpu_iack && !cpu_as_n};
			assign direct_in  = {cacheable, ~direct_out[0],
			                     ~(berr || direct_out[1]),
			                     ~ready, ~(ready && wide),
			                     wide ? din32 : {din, din}};

			assign {longword, as_n, rw_n, siz, fc, addr, board_do} = turbo ?
				{long_q, as_q, rw_q, siz_q, fc_q, a_q, do_q} : direct_out[73:2];
			assign {cpu_ciin_n, cpu_avec_n, cpu_berr_n,
			        bus_dsack1_n, bus_dsack0_n, bus_di} = turbo ?
				{cache_q, ~avec_q, ~berr_q,
				 ~(wide_q ? wide_ack : ack_q), ~(wide_ack && wide_q),
				 wide_q ? din32 : {din_q, din_q}} : direct_in;
		end else begin : g_adapter
			assign addr         = a_q;
			assign fc           = fc_q;
			assign siz          = siz_q;
			assign rw_n         = rw_q;
			assign as_n         = as_q;
			assign board_do     = do_q;
			assign longword     = long_q;
			assign bus_di       = l2_hit ? l2_data : wide_q ? din32 : {din_q, din_q};
			assign bus_dsack0_n = ~(l2_hit || (wide_ack && wide_q));
			assign bus_dsack1_n = ~(l2_hit || (wide_q ? wide_ack : ack_q));
			assign cpu_berr_n   = ~berr_q;
			assign cpu_avec_n   = ~avec_q;
			assign cpu_ciin_n   = l2_hit || cache_q;
		end
	end else begin : g_bus
		// OCS marks an operand's first bus cycle, one clk before AS.
		logic long_q;
		initial long_q = 1'b0;
		always @(posedge clk) if (!ocs_n) long_q <= (cpu_siz == 2'b00);

		assign addr         = cpu_a;
		assign fc           = cpu_fc;
		assign siz          = cpu_siz;
		assign rw_n         = cpu_rw_n;
		assign as_n         = cpu_as_n | no_device | cpu_fpu;
		assign board_do     = cpu_do;
		assign longword     = long_q;
		assign bus_di       = wide ? din32 : {din, din};
		assign bus_dsack0_n = ~(ready && wide);
		assign bus_dsack1_n = ~ready;
		assign cpu_berr_n   = ~(berr || (no_device && !cpu_as_n));
		assign cpu_avec_n   = ~(cpu_iack && !cpu_as_n);
		assign cpu_ciin_n   = cacheable;
	end endgenerate

	// ------------------------------------------------------------------
	// Strobes and data
	// ------------------------------------------------------------------
	// Write strobes go out with AS, ahead of the CPU's DS: sdram.v takes the
	// byte enables early in the slot. The data is already on the pins.
	assign uds_n    = as_n | addr[0];
	assign lds_n    = as_n | (~addr[0] & (siz == 2'b01));
	assign dout     = board_do[31:16];
	assign dout32   = board_do;
	assign reset_n  = ~reset_oe;

	// The first byte is at addr[1:0]; siz counts the rest (0 means four).
	wire [2:0] last_byte = {1'b0, addr[1:0]} + {1'b0, siz - 2'd1};
	assign be[3] = (addr[1:0] == 2'd0);
	assign be[2] = (addr[1:0] <= 2'd1) && (last_byte >= 3'd1);
	assign be[1] = (addr[1:0] <= 2'd2) && (last_byte >= 3'd2);
	assign be[0] = (last_byte >= 3'd3);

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
