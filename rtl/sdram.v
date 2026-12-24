//
// sdram.v
//
// sdram controller implementation for the MiST board
//
// Copyright (c) 2015 Till Harbaum <till@harbaum.org>
//
// This source file is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published
// by the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This source file is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <http://www.gnu.org/licenses/>.
//

module sdram #(
	parameter ENABLE_SCAN = 0, // scan arbitration requires stallable legacy clients
	parameter ENABLE_CARD_CACHE = 0
)
(
	// interface to the MT48LC16M16 chip
	output              sd_clk,
	inout wire [15:0]   sd_data,    // 16 bit bidirectional data bus
	output reg [12:0]   sd_addr,    // 13 bit multiplexed address bus
	output     [1:0]    sd_dqm,     // two byte masks
	output reg [1:0]    sd_ba,      // two banks
	output              sd_cs,      // a single chip select
	output              sd_we,      // write enable
	output              sd_ras,     // row address select
	output              sd_cas,     // columns address select

	// cpu/chipset interface
	input               init,       // init signal after FPGA config to initialize RAM
	input               clk_64,     // sdram is accessed at 64MHz
	input               clk_8,      // 8MHz chipset clock to which sdram state machine is synchonized

	input [15:0]        din,        // data input from chipset/cpu
	output reg [15:0]   dout,       // data output to chipset/cpu
	input [25:0]        addr,       // 26 bit word address (bit 24 = col A9, 64MB+
	                                // modules; bit 25 = second chip, 128MB modules)
	input [1:0]         ds,         // upper/lower data strobe
	input               oe,         // cpu/chipset requests read
	input               we,         // cpu/chipset requests write
`ifdef IIVI_MC68030
	// 32-bit access in one slot: addr is even, and the second word is the next
	// beat of the read burst or a second write command. Needs ENABLE_SCAN.
	input               wide,
	input [15:0]        din2,
	input [1:0]         ds2,
	output reg [15:0]   dout2,      // valid with dout
`endif
	output              ram_ready,  // 1 = dout holds valid data for addr
	output              write_ready, // 1 = a write to addr reached CAS this slot
	output reg [25:0]   dout_addr,
	output reg          dout_valid,
	output              legacy_ready, // slot accepts oe or we on this edge
	output              legacy_served,
	input               reserve_slot, // fixed-time disk and download slot
	input               reserve_next,

	input               card_rd,      // request held through completion
	input               card_wr,
	input [25:0]        card_addr,
	input [15:0]        card_din,
	input [1:0]         card_ds,
	output      [15:0]   card_dout,
	output reg          card_ready,
	output              card_cached,  // read result independent of the slot latch

	input               scan_valid,  // hold valid and address through scan_ready
	input               scan_urgent, // may rise while a request is pending
	input [25:0]        scan_addr,
	output              scan_ready,
	output reg [15:0]   scan_data,
	output reg          scan_beat_valid,
	output reg          scan_done,   // asserted with the eighth valid beat

	// Diagnostics: {slots the oe/we request has waited, arbiter flags}
	output reg [31:0]   dbg
);

localparam RASCAS_DELAY   = 3'd2;
localparam BURST_LENGTH   = ENABLE_SCAN ? 3'b011 : 3'b000;
localparam ACCESS_TYPE    = 1'b0;   // 0=sequential, 1=interleaved
localparam CAS_LATENCY    = 3'd2;   // 2/3 allowed
localparam OP_MODE        = 2'b00;  // only 00 (standard operation) allowed
localparam NO_WRITE_BURST = 1'b1;   // 0= write burst enabled, 1=only single access write

localparam MODE = { 3'b000, NO_WRITE_BURST, OP_MODE, CAS_LATENCY, ACCESS_TYPE, BURST_LENGTH};


// ---------------------------------------------------------------------
// ------------------------ cycle state machine ------------------------
// ---------------------------------------------------------------------

// Eight 65 MHz memory clocks per chipset slot.

localparam STATE_FIRST     = 3'd0;   // first state in cycle
localparam STATE_CMD_START = 3'd0;   // state in which a new command can be started
localparam STATE_CMD_CONT  = STATE_CMD_START  + RASCAS_DELAY; // command can be continued
// Sample BL8 one controller edge after the CL2 SDRAM edge. Delaying
// another clock would sample the next beat. Keep legacy publication at T6.
localparam STATE_BURST_READ = STATE_CMD_CONT + CAS_LATENCY + 3'd1;
localparam STATE_READ       = STATE_BURST_READ + 3'd1;
localparam STATE_LAST      = 3'd7;  // last state in cycle

reg [2:0] t = STATE_FIRST;
always @(posedge clk_64) begin
	// Align state 0 to the rising edge of clk_8.
	if(((t == STATE_LAST)  && ( clk_8 == 0)) ||
		((t == STATE_FIRST) && ( clk_8 == 1)) ||
		((t != STATE_LAST) && (t != STATE_FIRST)))
			t <= t + 3'd1;
end

// ---------------------------------------------------------------------
// --------------------------- startup/reset ---------------------------
// ---------------------------------------------------------------------

// JEDEC SDR-SDRAM init: ~118us of NOPs after the clock starts (the chip
// wants 100us of stable clock before the first command — the FPGA was just
// reconfigured, so the SDRAM clock was dead/floating until now), then
// PRECHARGE ALL -> 8x AUTO REFRESH -> LOAD MODE. The previous sequence
// (31 chipset cycles ~4us, ZERO refreshes; its "wait 1ms" comment was wrong)
// relied on the chip state the PREVIOUS core left behind; whether the mode
// register write took was per-load luck — suspected cause of the cold-load
// flakiness that clears after loading a different core first.
// The ladder is content-preserving (NOPs/refreshes/MRS only), so it is also
// safe to re-run via `init` on a warm user reset while the ROM is in SDRAM.
reg [9:0] reset;
always @(posedge clk_64) begin
	if(init)	reset <= 10'h3ff;
	else if((t == STATE_LAST) && (reset != 0))
		reset <= reset - 10'd1;
end

initial reset = 10'h3FF;

// ---------------------------------------------------------------------
// ------------------ generate ram control signals ---------------------
// ---------------------------------------------------------------------

// all possible commands
localparam CMD_INHIBIT         = 4'b1111;
localparam CMD_NOP             = 4'b0111;
localparam CMD_ACTIVE          = 4'b0011;
localparam CMD_READ            = 4'b0101;
localparam CMD_WRITE           = 4'b0100;
localparam CMD_BURST_TERMINATE = 4'b0110;
localparam CMD_PRECHARGE       = 4'b0010;
localparam CMD_AUTO_REFRESH    = 4'b0001;
localparam CMD_LOAD_MODE       = 4'b0000;

reg [3:0] sd_cmd;   // current command sent to sd ram

// Chip targeting (2026-07-15, 68MB support): nCS is now driven from its own
// register instead of sd_cmd[3]. MiSTer 128MB modules carry TWO 64MB chips
// (2x AS4C32M16SB) and INVERT nCS into the second one (PSX_MiSTer sdram.sv
// precedent: `SDRAM_nCS = chip`), so the nCS LEVEL selects the chip a
// command goes to: 0 = chip 0 (all of a 32/64MB module), 1 = chip 1 (upper
// 64MB of a 128MB module). The idle level stays 1 exactly like the old
// CMD_INHIBIT encoding: chip 0 sees INHIBIT, chip 1 sees NOP — both no-ops.
// On 32/64MB modules a chip-1 command is simply ignored (nCS=1 = deselected);
// the OSD gating in MacIIvi.sv keeps addr[25] at 0 for those modules.
reg sd_cs_r = 1'b1;

// drive control signals according to current command
assign sd_cs  = sd_cs_r;
assign sd_ras = sd_cmd[2];
assign sd_cas = sd_cmd[1];
assign sd_we  = sd_cmd[0];
// DQM shares pins with A12/A11 BY BOARD DESIGN: the SDRAM module PCB shorts
// A12/A11 to DQMH/DQML to save connector pins, and both chips' column space
// stops at A9 (+A10 auto-precharge), so A12/A11 are column don't-cares. The
// row phase uses them as real row bits (DQM is ignored outside data phases).
assign sd_dqm = sd_addr[12:11];

reg oe_latch, we_latch;
`ifdef IIVI_MC68030
reg wide_latch;
`endif
reg rfsh_chip = 1'b0;   // idle-slot refresh alternates between the two chips

// Address-capture latch (2026-06-25): the SDRAM column (issued at the CAS phase,
// STATE_CMD_CONT) must use the address sampled at the command slot
// (STATE_CMD_START), NOT a live `addr`. A normal CPU access holds `addr` stable
// across the whole slot, so for it latched == live and this changes nothing. But
// the BORROWED PMMU-walk bus cycle's address is not stable from the slot to the
// CAS phase: taking the column from live `addr` row/column-mismatched and returned
// the WRONG location's data -> bad page-table descriptor -> the 10MB-boot Sad Mac
// / intermittent boot (the failure point shifts with bus phase, so it sometimes
// happens to align and boots). The row is already taken at the slot
// (sd_addr <= {addr[23],addr[19:8]} below), so the access already relies on `addr`
// being valid then; this just makes the column use that same instant. Write DATA
// and byte strobes stay LIVE (valid only at the CAS phase). This replaces the
// 2026-06-24 pending-service latch, whose late re-service path corrupted normal
// SDRAM accesses (gray-stall, builds #13/#14/#16).
reg [25:0] addr_latch;

// Read-data-valid handshake (2026-06-25): a RAM/VRAM READ's DTACK (in MacIIvi.sv)
// must wait for the SDRAM to ACTUALLY finish the read, not fire at slot-start. The
// borrowed PMMU-walk read otherwise gets a slot-start DTACK and the walker latches
// `dout` before the read completes -> it captures stale bus data (the 10MB-boot Sad
// Mac). That the re-read retry boots PROVES the data is in SDRAM and the single read
// was merely mis-timed. dout_addr/dout_valid record which address `dout` currently
// holds; any write invalidates it, so a read can never return pre-write data.
reg        write_valid;
reg [15:0] sd_drive;
reg sd_drive_en;
assign sd_data = sd_drive_en ? sd_drive : 16'hzzzz;
assign ram_ready = dout_valid && (dout_addr == addr);
assign write_ready = write_valid && (addr_latch == addr);

// A burst occupies two slots. The second aligned burst of an unaligned
// request arbitrates again, so neither half can cross a row or chip.
reg scan_busy, scan_split, scan_second, burst_card;
reg [3:0] scan_cycle;
reg [25:0] scan_block, scan_split_block;
reg [2:0] scan_offset;
reg [1:0] scan_run;
reg [7:0] refresh_age;
reg [15:0] legacy_read_data;
reg [15:0] card_read_data;
reg card_slot, legacy_slot;
assign legacy_served = legacy_slot;

localparam CARD_CACHE = ENABLE_SCAN && ENABLE_CARD_CACHE;
wire [15:0] cached_data;
wire prefetch_valid;
wire [25:0] prefetch_block;
wire card_miss = CARD_CACHE && card_rd && !card_cached && !card_ready;
assign card_dout = card_cached ? cached_data : card_read_data;

wire slot_start = !init && (reset == 0) && (t == STATE_CMD_START) && clk_8 && !scan_busy;
// The slot before disk service cannot fit BL8. A single-word read can
// complete there even when scanout needs all available two-slot bursts.
wire card_single_read = card_rd && (!CARD_CACHE || (reserve_next && card_miss));
wire card_req = ENABLE_SCAN && !reserve_slot && !card_ready && (card_single_read || card_wr);
wire legacy_req = oe || we || card_req;
// Leave room for a reserved slot or an in-flight burst before refresh.
wire refresh_due = ENABLE_SCAN && (refresh_age >= 8'd215) &&
                   !(reserve_slot && legacy_req);
wire burst_slot = ENABLE_SCAN && !reserve_slot && !reserve_next;
wire foreground_waiting = legacy_req || card_miss;
wire choose_scan = burst_slot && (scan_split || scan_valid) &&
                   (foreground_waiting ? (scan_urgent && scan_run < 2) :
                                         (scan_urgent || !prefetch_valid));
wire choose_demand = burst_slot && !choose_scan && card_miss;
wire choose_prefetch = burst_slot && !choose_scan && !choose_demand &&
                       !card_miss && !legacy_req && prefetch_valid;
wire choose_card_burst = choose_demand || choose_prefetch;
assign scan_ready = slot_start && !refresh_due && choose_scan && !scan_split;
wire choose_legacy = slot_start && !refresh_due && !choose_scan && !choose_card_burst && legacy_req;
assign legacy_ready = slot_start && !refresh_due && !choose_scan && !choose_card_burst && !card_req;
wire [25:0] legacy_addr = card_req ? card_addr : addr;

// Wait count: 8 MHz slot boundaries the oe/we request has sat unserved,
// saturating. Climbs without bound only when the request is starved.
reg [15:0] legacy_wait;
always @(posedge clk_64) begin
	if (!(oe || we) || legacy_ready)
		legacy_wait <= 16'd0;
	else if (t == STATE_CMD_START && clk_8 && legacy_wait != 16'hffff)
		legacy_wait <= legacy_wait + 16'd1;
	dbg <= {legacy_wait,
	        init, reset != 0, reserve_slot, reserve_next,
	        refresh_due, scan_busy, scan_valid, scan_urgent,
	        oe, we, card_rd, card_wr,
	        card_cached, card_ready, card_slot, legacy_slot};
end

wire [25:0] next_block = choose_demand ? {card_addr[25:3], 3'b000} :
                         choose_prefetch ? prefetch_block :
                         scan_split ? scan_split_block : {scan_addr[25:3], 3'b000};
wire [2:0] beat = scan_cycle[2:0] - STATE_BURST_READ;

generate if (CARD_CACHE) begin : cache
	// Four 16-byte lines. A miss starts at the requested word; BL8 wraps
	// within the line. Filled words can be read before the burst ends.
	reg [3:0] valid;
	reg [22:0] tag [0:3];
	reg [127:0] data [0:3];
	reg [1:0] victim, fill_way;
	reg [7:0] filled_words;
	reg pending;
	reg [22:0] pending_tag;
	wire [2:0] fill_word = scan_block[2:0] + beat;
	wire [3:0] hit, prefetched;
	wire [15:0] hit_data [0:3];
	wire launch = slot_start && !refresh_due && choose_card_burst;
	wire filling = scan_busy && burst_card && scan_cycle >= STATE_BURST_READ;
	wire writing = t == STATE_CMD_CONT && card_slot && we_latch;

	genvar way;
	for (way = 0; way < 4; way = way + 1) begin : line
		assign hit[way] = tag[way] == card_addr[25:3] &&
		                  (valid[way] || (scan_busy && burst_card && fill_way == way &&
		                                  filled_words[card_addr[2:0]]));
		assign hit_data[way] = hit[way] ? data[way][16 * card_addr[2:0] +: 16] : 16'd0;
		assign prefetched[way] = valid[way] && tag[way] == pending_tag;
		always @(posedge clk_64) begin
			if (launch && victim == way)
				tag[way] <= next_block[25:3];
			if (filling && fill_way == way)
				data[way][16 * fill_word +: 16] <= sd_data;
			// The pin controller serializes fills and writes. Update at
			// CAS, before the card can accept a read after a posted write.
			if (writing && valid[way] && tag[way] == addr_latch[25:3]) begin
				if (card_ds[0]) data[way][16 * addr_latch[2:0] +: 8] <= card_din[7:0];
				if (card_ds[1]) data[way][16 * addr_latch[2:0] + 8 +: 8] <= card_din[15:8];
			end
		end
	end
	assign card_cached = card_rd && !init && reset == 0 && (|hit);
	assign cached_data = hit_data[0] | hit_data[1] | hit_data[2] | hit_data[3];
	assign prefetch_valid = pending && !(|prefetched);
	assign prefetch_block = {pending_tag, 3'b000};

	always @(posedge clk_64) begin
		if (init || reset != 0) begin
			valid <= 4'd0;
			victim <= 2'd0;
			filled_words <= 8'd0;
			pending <= 1'b0;
		end else if (launch) begin
			valid[victim] <= 1'b0;
			fill_way <= victim;
			victim <= victim + 2'd1;
			filled_words <= 8'd0;
			pending_tag <= next_block[25:3] + 23'd1;
			// Prefetch after a forward line transition. Random misses
			// should leave the next burst slot free for demand or scanout.
			pending <= choose_demand && (|valid) && pending_tag == card_addr[25:3] &&
			           card_addr[17:3] != 15'h7fff;
		end else begin
			if (|prefetched) pending <= 1'b0;
			if (filling) begin
				filled_words[fill_word] <= 1'b1;
				if (beat == 3'd7) valid[fill_way] <= 1'b1;
			end
		end
	end
end else begin : no_cache
	assign card_cached = 1'b0;
	assign cached_data = 16'd0;
	assign prefetch_valid = 1'b0;
	assign prefetch_block = 26'd0;
end endgenerate

always @(posedge clk_64) begin
	sd_cmd <= CMD_INHIBIT;  // default: idle (with nCS=1: INHIBIT to chip 0,
	sd_cs_r <= 1'b1;        // NOP to a 128MB module's inverted-nCS chip 1)
	sd_drive_en <= 1'b0;
	scan_beat_valid <= 1'b0;
	scan_done <= 1'b0;

	if(init || reset != 0) begin
		dout_valid <= 1'b0;
		write_valid <= 1'b0;
		card_ready <= 1'b0;
		card_slot <= 1'b0;
		legacy_slot <= 1'b0;
		{oe_latch, we_latch} <= 2'b00;
		scan_busy <= 1'b0;
		burst_card <= 1'b0;
		scan_split <= 1'b0;
		scan_run <= 2'd0;
		refresh_age <= 8'd0;
		// init ladder, one command slot per chipset cycle (~123ns apart), run
		// for BOTH chips of a 128MB module (even slot = chip 0, odd = chip 1;
		// on 32/64MB modules the chip-1 slots land on a deselected nCS and are
		// inert): 1023..67 = NOP wait, 66/65 = PRECHARGE ALL, 58..43 = 8x AUTO
		// REFRESH each, 4/3 = LOAD MODE. Same-chip commands are >=246ns apart,
		// so tRP/tRFC/tMRD are satisfied by orders of magnitude.
		if(!init && t == STATE_CMD_START && clk_8) begin

			if(reset == 66 || reset == 65) begin
				sd_cmd <= CMD_PRECHARGE;
				sd_cs_r <= reset[0];
				sd_addr[10] <= 1'b1;      // precharge all banks
			end

			if(reset >= 43 && reset <= 58) begin
				sd_cmd <= CMD_AUTO_REFRESH;
				sd_cs_r <= reset[0];
			end

			if(reset == 4 || reset == 3) begin
				sd_cmd <= CMD_LOAD_MODE;
				sd_cs_r <= reset[0];
				sd_addr <= MODE;
				sd_ba <= 2'b00;           // required; a re-init finds the last bank
			end

		end
	end else begin
		if (ENABLE_SCAN && refresh_age != 8'hff) refresh_age <= refresh_age + 8'd1;

		if (scan_busy) begin
			scan_cycle <= scan_cycle + 4'd1;
			if (scan_cycle == STATE_CMD_CONT) begin
				sd_cmd <= CMD_READ;
				sd_cs_r <= scan_block[25];
				sd_addr <= {2'b00, 1'b1, scan_block[24], scan_block[22], scan_block[7:0]};
			end
			if (scan_cycle >= STATE_BURST_READ) begin
				if (!burst_card && (scan_second ? (beat < scan_offset) : (beat >= scan_offset))) begin
					scan_data <= sd_data;
					scan_beat_valid <= 1'b1;
					scan_done <= scan_second ? (beat == scan_offset - 3'd1)
					                        : (beat == 3'd7 && !scan_split);
				end
				if (beat == 3'd7) scan_busy <= 1'b0;
			end
		end

		// normal operation

		// card_ready holds until the card drops its request: each request is
		// served once, and a ready can never belong to the previous one.
		if (!card_rd && !card_wr) card_ready <= 1'b0;

		// RAS phase
		// -------------------  cpu/chipset read/write ----------------------
		if(slot_start) begin
			write_valid <= 1'b0;
			card_slot <= choose_legacy && card_req;
			legacy_slot <= choose_legacy && !card_req;
			{oe_latch, we_latch} <= 2'b00;
			if (!refresh_due && (choose_scan || choose_card_burst)) begin
				scan_busy <= 1'b1;
				scan_cycle <= 4'd1;
				burst_card <= choose_card_burst;
				scan_block <= {next_block[25:3], choose_demand ? card_addr[2:0] : 3'd0};
				if (choose_scan) begin
					scan_second <= scan_split;
					scan_split <= !scan_split && (scan_addr[2:0] != 0);
					if (!scan_split) begin
						scan_offset <= scan_addr[2:0];
						scan_split_block <= next_block + 26'd8;
					end
					if (scan_run < 2) scan_run <= scan_run + 2'd1;
				end else if (choose_demand) scan_run <= 2'd0;
				sd_cmd <= CMD_ACTIVE;
				sd_cs_r <= next_block[25];
				sd_addr <= {next_block[23], next_block[19:8]};
				sd_ba <= next_block[21:20];
			end else if (choose_legacy) begin
				{oe_latch, we_latch} <= card_req ? {card_single_read, card_wr} : {oe && !we, we};
`ifdef IIVI_MC68030
				wide_latch <= wide && !card_req;
`endif
				if (!card_req && we) dout_valid <= 1'b0;
				scan_run <= 2'd0;
				// Capture the access address NOW for the CAS column (see the
				// addr_latch comment above). A12 = addr[23] (13th row bit);
				// nCS level = addr[25] picks the chip on 128MB modules.
				addr_latch <= legacy_addr;
				sd_cmd <= CMD_ACTIVE;
				sd_cs_r <= legacy_addr[25];
				sd_addr <= {legacy_addr[23], legacy_addr[19:8]};
				sd_ba <= legacy_addr[21:20];
		// ------------------------ no access --------------------------
			end else begin
				// Refresh alternates chips. A chip 1 command is inert on
				// single-chip modules.
				sd_cmd <= CMD_AUTO_REFRESH;
				sd_cs_r <= rfsh_chip;
				rfsh_chip <= ~rfsh_chip;
				refresh_age <= 8'd0;
			end
		end

		// CAS phase. The column comes from the LATCHED address, so a borrowed
		// walk read's row and column always reference the same location. Write
		// DATA and the byte strobes stay LIVE — they are only valid at CAS.
		if(t == STATE_CMD_CONT && (we_latch || oe_latch)) begin
			write_valid <= we_latch && !card_slot;
			if (card_slot && we_latch) card_ready <= 1'b1;
			sd_cmd <= we_latch?CMD_WRITE:CMD_READ;
			sd_cs_r <= addr_latch[25];   // same chip as the ACTIVE row
			if (we_latch) begin
				sd_drive <= card_slot ? card_din : din;
				sd_drive_en <= 1'b1;
			end
			// always return both bytes in a read. The cpu may not
			// need it, but the caches need to be able to store everything
			// Column: A10 selects auto precharge, A9=addr[24] (the 10th column
			// bit on 64MB+ chips; always 0 for accesses below 32MB, so 32MB
			// MT48LC16M16 modules are unaffected).
`ifdef IIVI_MC68030
			sd_addr <= {we_latch ? ~(card_slot ? card_ds : ds) : 2'b00,
			            !ENABLE_SCAN || (we_latch && !wide_latch),
			            addr_latch[24], addr_latch[22], addr_latch[7:0]};
`else
			sd_addr <= {we_latch ? ~(card_slot ? card_ds : ds) : 2'b00, !ENABLE_SCAN || we_latch,
			            addr_latch[24], addr_latch[22], addr_latch[7:0]};
`endif
		end
`ifdef IIVI_MC68030
		// Second word of a 32-bit write, closing the row.
		if (t == STATE_CMD_CONT + 3'd1 && we_latch && wide_latch) begin
			sd_cmd <= CMD_WRITE;
			sd_cs_r <= addr_latch[25];
			sd_drive <= din2;
			sd_drive_en <= 1'b1;
			sd_addr <= {~ds2, 1'b1, addr_latch[24], addr_latch[22], addr_latch[7:1], 1'b1};
		end
`endif

		// Data ready: latch dout AND publish it as valid for addr_latch, so the
		// RAM-read DTACK in MacIIvi.sv only fires once this read has truly completed.
		if (ENABLE_SCAN && t == STATE_BURST_READ && oe_latch)
			legacy_read_data <= sd_data;
		if (t == STATE_READ && oe_latch) begin
			if (card_slot) begin
				card_read_data <= legacy_read_data;
				card_ready <= 1'b1;
			end else begin
				dout       <= ENABLE_SCAN ? legacy_read_data : sd_data;
`ifdef IIVI_MC68030
				dout2      <= sd_data;   // the beat after legacy_read_data
`endif
				dout_addr  <= addr_latch;
				dout_valid <= 1'b1;
			end
			if (ENABLE_SCAN) begin
				// Close a legacy BL8 read after its first captured word.
				sd_cmd <= CMD_PRECHARGE;
				sd_cs_r <= addr_latch[25];
				sd_addr <= 13'd0;
			end
		end

	end
end

altddio_out
#(
	.extend_oe_disable("OFF"),
	.intended_device_family("Cyclone V"),
	.invert_output("OFF"),
	.lpm_hint("UNUSED"),
	.lpm_type("altddio_out"),
	.oe_reg("UNREGISTERED"),
	.power_up_high("OFF"),
	.width(1)
)
sdramclk_ddr
(
	.datain_h(1'b0),
	.datain_l(1'b1),
	.outclock(clk_64),
	.dataout(sd_clk),
	.aclr(1'b0),
	.aset(1'b0),
	.oe(1'b1),
	.outclocken(1'b1),
	.sclr(1'b0),
	.sset(1'b0)
);

endmodule
