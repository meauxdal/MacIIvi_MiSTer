// The IIvx's CPU, FPU and bus adapter for tb_fpu_adv.cpp. The board here is
// 64 KB of RAM on a 16 MHz bus with a varying number of wait states.
//   NARROW  a 16-bit port instead of a 32-bit one
//   NMI     level 7 interrupts at swept times. The handler saves the FPU, uses
//           it and restores it.
module fpu_adv_top (
	input  wire        clk_80,
	input  wire        clk_40,
	input  wire        reset,

	input  wire        ram_wr_en,
	input  wire [13:0] ram_wr_addr,
	input  wire [31:0] ram_wr_data,
	input  wire [13:0] ram_rd_addr,
	output wire [31:0] ram_rd_data,

	output wire [31:0] dbg_pc,
	output wire [15:0] dbg_sr,
	output wire  [7:0] dbg_state,
	output wire        dbg_inst
);
	reg         phi1 = 0, dtack_n = 1;
	wire        phi2 = !phi1;
	wire [31:0] addr, dout32;
	wire  [2:0] fc;
	wire  [3:0] be;
	wire [15:0] dout;
	wire        as_n, uds_n, lds_n, rw_n;
	reg  [31:0] din32;
	reg   [2:0] ipl = 3'b111;
`ifdef NARROW
	wire        wide = 0;
`else
	wire        wide = 1;
`endif

	mc68030_iivi #(.FAST(1), .FPU(1)) u_cpu (
		.clk (clk_40), .clk_cpu (clk_40), .clk_bus (clk_80), .reset (reset),
		.phi1 (phi1), .phi2 (phi2), .phi2_due (),
		.addr (addr), .fc (fc), .as_n (as_n), .uds_n (uds_n), .lds_n (lds_n),
		.rw_n (rw_n), .longword (), .dout (dout),
		.din (addr[1] ? din32[15:0] : din32[31:16]),
		.wide (wide), .be (be), .dout32 (dout32), .din32 (din32),
		.dtack_n (dtack_n), .berr (1'b0), .cacheable (1'b1), .ipl (ipl),
		.reset_n (), .E_PosClkEn (), .E_NegClkEn (), .vma_n (), .vpa_n (1'b1)
	);
	assign dbg_pc    = u_cpu.cpu.dbg_pc;
	assign dbg_sr    = u_cpu.cpu.dbg_sr;
	assign dbg_inst  = u_cpu.cpu.retire_valid;
	assign dbg_state = 8'd0;

	// ------------------------------------------------------------------
	// RAM, with the NMI vector and handler over it
	// ------------------------------------------------------------------
	reg [31:0] ram [0:16383];
	assign ram_rd_data = ram[ram_rd_addr];

	reg [15:0] handler [0:31];
	integer i;
	initial begin
		for (i = 0; i < 32; i = i + 1) handler[i] = 16'h4e71;
		handler[0]  = 16'hf327;                          // fsave -(sp)
		handler[1]  = 16'hf227; handler[2]  = 16'he0ff;  // fmovem.x fp0-fp7,-(sp)
		handler[3]  = 16'hf227; handler[4]  = 16'hbc00;  // fmovem.l control,-(sp)
		handler[5]  = 16'hf23c; handler[6]  = 16'h9000;  // fmove.l #0,fpcr
		handler[7]  = 16'h0000; handler[8]  = 16'h0000;
		handler[9]  = 16'hf200; handler[10] = 16'h5c0c;  // fmovecr #$0c,fp0
		handler[11] = 16'hf200; handler[12] = 16'h00a3;  // fmul.x fp0,fp1
		handler[13] = 16'hf200; handler[14] = 16'h0104;  // fsqrt.x fp0,fp2
		handler[15] = 16'hf21f; handler[16] = 16'h9c00;  // fmovem.l (sp)+,control
		handler[17] = 16'hf21f; handler[18] = 16'hd0ff;  // fmovem.x (sp)+,fp0-fp7
		handler[19] = 16'hf35f;                          // frestore (sp)+
		handler[20] = 16'h4e73;                          // rte
	end

	// The Mac's ROM, for its own FPU test
	reg [31:0] rom [0:262143];
	integer file;
	initial begin
		file = $fopen("releases/boot0.rom", "rb");
		if (file == 0 || $fread(rom, file) != 1048576) $fatal(1, "releases/boot0.rom?");
		$fclose(file);
	end

	wire [31:0] word = (addr[31:20] == 12'h408) ? rom[addr[19:2]] :
		(addr[31:16] == 16'd1) ?
			{handler[{addr[5:2], 1'b0}], handler[{addr[5:2], 1'b1}]} :
`ifdef NMI
		(addr == 32'h7c) ? 32'h00010000 :
`endif
		ram[addr[15:2]];
	wire  [3:0] lanes = wide ? be : addr[1] ? {2'b00, !uds_n, !lds_n} : {!uds_n, !lds_n, 2'b00};
	wire [31:0] data  = wide ? dout32 : {dout, dout};

	reg [15:0] lfsr = 16'hace1;
	reg  [1:0] waits = 0;
	always @(posedge clk_40) begin
		phi1 <= !phi1;
		lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
		if (ram_wr_en) ram[ram_wr_addr] <= ram_wr_data;
		if (as_n) begin
			dtack_n <= 1;
			waits   <= lfsr[1:0];
		end else if (dtack_n && fc != 3'd7) begin
			waits <= waits - 2'd1;
			if (waits == 0) begin
				dtack_n <= 0;
				if (rw_n) din32 <= word;
				else begin
					if (lanes[3]) ram[addr[15:2]][31:24] <= data[31:24];
					if (lanes[2]) ram[addr[15:2]][23:16] <= data[23:16];
					if (lanes[1]) ram[addr[15:2]][15:8]  <= data[15:8];
					if (lanes[0]) ram[addr[15:2]][7:0]   <= data[7:0];
				end
			end
		end
	end

	// ------------------------------------------------------------------
	// Checks and interrupts
	// ------------------------------------------------------------------
	integer strays = 0, taken = 0, midway = 0, idle = 0, busy = 0;
	reg as_d = 1;
	always @(posedge clk_40) begin
		as_d <= as_n;
		if (as_d && !as_n) begin
			if (fc == 3'd7 && addr[19:16] != 4'hf) strays <= strays + 1;
			if (fc == 3'd7 && addr[19:16] == 4'hf) taken <= taken + 1;
			// format $9: the interrupt came in the middle of an FPU instruction
			if (fc == 3'd5 && !rw_n && dout32[15:0] == 16'h907c) midway <= midway + 1;
			if (fc == 3'd5 && !rw_n && dbg_pc[31:16] == 16'd1) begin
				if (dout32[31:16] == 16'h1f38) idle <= idle + 1;
				if (dout32[31:16] == 16'h1fd4) busy <= busy + 1;
			end
		end
	end
`ifdef NMI
	// Held until the handler starts, then again 5 to 215 clocks after it ends.
	integer gap = 0, delay = 200, held = 0, longest = 0;
	wire in_test = dbg_pc >= 32'hc00 && dbg_pc < 32'h2000;
	always @(posedge clk_40) begin
		held <= (reset || ipl == 3'b111) ? 0 : held + 1;
		if (!reset && held > longest) longest <= held;
		if (reset || !in_test) ipl <= 3'b111;
		else if (ipl == 3'b111) begin
			if (delay != 0) delay <= delay - 1;
			else begin
				ipl   <= 3'b000;
				gap   <= (gap + 7) % 211;
				delay <= 5 + gap;
			end
		end
	end
	final $display("longest wait for an interrupt: %0d CPU clocks", longest);
`endif
	final $display("board: %0d interrupts, %0d midway through an FPU instruction, FSAVE %0d idle %0d busy, %0d stray CPU space cycles",
		taken, midway, idle, busy, strays);
endmodule
