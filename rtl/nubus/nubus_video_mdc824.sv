// Apple Macintosh Display Card 8*24 (the non-GC card)
// Declaration ROM: 341-0868 (32 KB)
// Behavioral reference: Snow emulator core/src/mac/nubus/mdc12.rs
//   (NOT MAME nubus_48gc.cpp, which is the accelerated GC variant)
//
// Key differences from the Apple High Resolution Video Card (m2hires):
//   * NO inversion anywhere (VRAM, registers and ROM are all raw).
//   * Declaration ROM is on byte lane 3 (addr%4==3), not inverted.
//   * Flat register map at slot-local 0x20_xxxx (control / base / stride /
//     CRTC / RAMDAC), not the TFB quadrant decode.
//   * Resolution is chosen by the ROM reading MONITOR SENSE lines; the
//     monitor_512 input (OSD "Monitor" option) selects which monitor we
//     advertise: 0 = Macintosh 14" hi-res 640x480, sense [6,2,4,6];
//     1 = Macintosh 12" RGB 512x384, sense [2,2,0,2] (Snow MacMonitor codes).
//     A change takes effect on the next Mac reboot (Slot Manager re-probe).
//   * bpp comes from the RAMDAC control register mode field.
//
// The data-plane backend (dual-port VRAM-in-BRAM, port-B scanout, pixel
// extraction, NuBus halfword/ACK handling) is carried over from
// nubus_video_highres.sv.
//
// 1/2/4/8 bpp are supported (VRAM_WORDS BRAM words; 8 bpp @ 640x480 needs
// 300 KB).  24 bpp (RAMDAC mode 0xD) is stored packed, 3 bytes per pixel
// (640x480 = 900 KB of the 1 MB card): the CPU-side packed aperture is
// implemented on SDRAM and DDR3. Only DDR3 scans out packed pixels.

module nubus_video_mdc824 #(
    parameter SLOT_ID = 4'hE,
    parameter DEFAULT_MONOCHROME = 1'b0,
    parameter integer VRAM_WORDS = 196608,  // 16-bit words of card VRAM in BRAM (384 KB)
    // Total card size PRESENTED to the machine. The IIvi ROM's Slot Manager
    // (unlike the Mac II's) hard-fails the card when PrimaryInit's VRAM
    // sizing probe (write $AAAAAAAA @ byte $F4B00, read back) misses — the
    // 2026-07-11 sad Mac $0F/$33 (smRecNotFnd). Words [VRAM_WORDS,
    // TOTAL_WORDS) are the COLD TAIL: CPU-accessible via the ext_* port
    // (SDRAM window at word $100000), never scanned out. The visible
    // framebuffer (8bpp @ 640x480 = 300KB) always fits the BRAM portion.
    parameter integer TOTAL_WORDS = 524288,
    parameter SDRAM_VRAM = 0,
    parameter DDR_VRAM = 0
) (
    input clk,
    input reset,

    // CPU Interface (NuBus Slot)
    input [31:0] addr,
    input [15:0] data_in,
    output reg [15:0] data_out,
    input [1:0] uds_lds,
    input cpu_longword,
    input rw_n,
    input cpu_as_n,
    input select,
    output reg ack_n,
    output reg nmrq_n,

    // Video Output
    output [7:0] vga_r,
    output [7:0] vga_g,
    output [7:0] vga_b,
    output vga_hs,
    output vga_vs,
    output vga_blank,
    output vga_clk,

    // VRAM Port A — CPU read/write (via FSM), BRAM portion (word < VRAM_WORDS)
    output reg [24:0] vram_addr,
    output reg [15:0] vram_dout,
    input [15:0] vram_din,
    output vram_rd,
    output vram_wr,
    input vram_ready,

    // Cold-tail port — CPU read/write of words [VRAM_WORDS, TOTAL_WORDS).
    // Same handshake as the BRAM port; the top maps ext_word into the SDRAM
    // window at word $100000 and answers with ext_din/ext_ready. Shares
    // vram_dout for write data. ext_word = vram_addr[19:0] (card word).
    output ext_rd,
    output ext_wr,
    output [1:0] ext_ds,
    input [15:0] ext_din,
    input ext_ready,

    // VRAM Port B — dedicated scanout read (no cache, never misses)
    output     [24:0] vram_scan_addr,
    output            vram_scan_rd,
    input      [15:0] vram_scan_data,

    input             clk_mem,
    input             scan_reset,
    output            scan_valid,
    output            scan_urgent,
    output     [25:0] scan_addr,
    input             scan_ready,
    input             scan_beat_valid,
    input      [15:0] scan_data,
    input             scan_done,
    output     [15:0] scan_misses,

    input ddr_busy, ddr_valid,
    input [63:0] ddr_data,
    output [7:0] ddr_count, ddr_be,
    output [28:0] ddr_addr,
    output [63:0] ddr_write,
    output ddr_rd, ddr_we,

    // Declaration ROM download
    input        rom_wr,
    input [13:0] rom_waddr,
    input [15:0] rom_wdata,

    // Overlay control (MiSTer OSD)
    input        overlay_en,
    input        monochrome,
    input        monitor_512,   // OSD monitor select: 0=640x480 13", 1=512x384 12"

    // Pixel clock enable output
    output       ce_pixel,

    // JTAG debug exposures
    output       dbg_video_en,
    output [15:0] dbg_vram_wr_cnt,
    output [15:0] dbg_vram_fetch_cnt,
    output [15:0] dbg_irq_cnt,        // # of VBL IRQ assertions (nmrq_n falling)
    output [15:0] dbg_ack_cnt,        // # of bus cycles this card ACKed
    output        dbg_vblank_enable,  // is the card's VBL IRQ currently enabled?
    output [3:0]  dbg_state           // bus FSM state
);

    // ========================================================================
    // NuBus Slot Configuration — Slot E (same window as the hi-res card).
    //   Standard slot: addr[31:28]==F && addr[27:24]==E  ($FE00_0000..$FEFF_FFFF)
    //   Super slot:    addr[31:28]==E                     ($E000_0000..$EEFF_FFFF)
    // The 8*24 driver (per Snow) uses the standard "normal" slot space, where
    // the slot-local address is addr[23:0].
    // ========================================================================
    wire in_our_slot = (addr[31:28] == SLOT_ID) ||
                       (addr[31:28] == 4'hF && addr[27:24] == SLOT_ID);

    wire [23:0] local_addr = addr[23:0];

    // VRAM lives in dedicated on-chip BRAM (vram_ram).  VRAM_BASE high bits are
    // ignored by the BRAM (only the low word-index bits index it); kept for
    // parity with the hi-res card.  Size comes from the VRAM_WORDS parameter
    // (set in LBMacTwo.sv, same value as the vram_ram instance) — accesses
    // beyond it are acked-and-dropped / read $FFFF so the declaration ROM's
    // VRAM probe sees the real size.
    localparam VRAM_BASE = 25'h300000;

    // ========================================================================
    // Slot-local address decode (Snow mdc12 map):
    //   0x00_0000 - 0x1F_FFFF  VRAM (2 MB)
    //   0x20_0000 - 0x20_FFFF  registers / CRTC / RAMDAC
    //   0xFE_0000 - 0xFF_FFFF  declaration ROM (byte lane 3)
    // ========================================================================
    wire addr_is_vram = (local_addr[23:21] == 3'b000);          // 0x000000-0x1FFFFF
    wire addr_is_regs = (local_addr[23:16] == 8'h20);           // 0x200000-0x20FFFF
    wire addr_is_rom  = (local_addr[23:17] == 7'h7F);           // 0xFE0000-0xFFFFFF

    // ========================================================================
    // CLUT — 256 entries x 24-bit, stored as {B,G,R} (matches Snow palette
    // layout: low byte = R, mid = G, high = B).
    // ========================================================================
    (* ramstyle = "M10K" *) reg [23:0] clut [0:255];
    reg clut_we;
    reg [7:0] clut_waddr;
    reg [23:0] clut_wdata;
    integer ci;
    initial begin
        for (ci = 0; ci < 256; ci = ci + 1)
            clut[ci] = {ci[7:0], ci[7:0], ci[7:0]};  // default grayscale ramp
        clut[0] = 24'hEEEEEE;
        clut[1] = 24'h222222;
    end

    // ========================================================================
    // Declaration ROM — 32 KB, byte lane 3, NOT inverted.
    //   ROM byte index = local_addr[16:2]  (one byte per NuBus longword)
    //   responds only when local_addr[1:0]==2'b11 (lane 3)
    //
    // Stored 16-bit-wide (NOT byte-wide) so the block has a SINGLE write port and
    // infers cleanly as M10K.  A byte-wide array with the 2-byte-per-ioctl-word
    // download needs two write ports, which forces the whole 32 KB ROM (+ its
    // 32768:1 read mux) into logic cells and overflows the device.
    //
    // ROM byte index = local_addr[16:2] (one byte per NuBus longword, lane 3):
    //   word index = local_addr[16:3]; byte within word = local_addr[2]
    //   big-endian file -> even byte index (addr[2]==0) = high byte [15:8].
    // ========================================================================
    (* ramstyle = "M10K, no_rw_check" *) reg [15:0] rom [0:16383];
`ifdef SIMULATION
    initial begin
        integer fd;
        fd = $fopen("../releases/boot1.rom", "rb");
        if (fd == 0) $fatal(1, "Cannot open boot1.rom");
        if ($fread(rom, fd) != 32768) $fatal(1, "Incomplete boot1.rom");
        $fclose(fd);
    end
`endif

    reg [15:0] rom_word;
    always @(posedge clk) begin
        if (rom_wr) rom[rom_waddr] <= rom_wdata;
        rom_word <= rom[local_addr[16:3]];
    end
    wire [7:0] rom_rdata = local_addr[2] ? rom_word[7:0] : rom_word[15:8];

    // Lane-3 byte visibility on the 16-bit bus: the byte at longword offset
    // 3 (A1:A0 == 11) is the LOW (LDS) byte of the A1==1 half-word. It must
    // be served for BYTE reads at the odd address AND for WORD reads at
    // A1==1 (A0==0, LDS strobed) — the Slot Manager's sResource/driver
    // copies use word/long accesses, and the old A0-inclusive compare
    // (local_addr[1:0]==2'b11) returned $FF for every such read, corrupting
    // the copied driver code -> sad Mac $0F/$33 after PrimaryInit
    // (2026-07-11; mdc_bench word-read case). D[15:8] (byte 2, lane 2) is
    // always open ($FF) on this lane-3 card.
    wire rom_lane_valid = local_addr[1] && uds_lds[0];

    // ========================================================================
    // Registers
    // ========================================================================
    reg [15:0] ctrl;          // control register (sense / pixelclock / reset)
    reg [31:0] base_reg;      // screen base (units of 32 bytes)
    reg [31:0] stride_reg;    // scanline stride (units of 4 bytes, <<3 for 24bpp)
    reg [7:0]  ramdac_ctrl;   // RAMDAC control (bpp mode in bits [4:1])
    reg [31:0] palette_addr;  // RAMDAC palette write index
    reg [31:0] pal_wr;        // palette write accumulator (R,G,B byte sequence)
    reg [1:0]  pal_cnt;       // 0->R, 1->G, 2->B
    reg        vblank_enable;

    // ---- Monitor sense (Snow MacMonitor::sense codes):
    //   Macintosh 14" hi-res (640x480) = [6,2,4,6]
    //   Macintosh 12" RGB   (512x384) = [2,2,0,2]
    wire [2:0] msense0 = monitor_512 ? 3'd2 : 3'd6;
    wire [2:0] msense1 = monitor_512 ? 3'd2 : 3'd2;
    wire [2:0] msense2 = monitor_512 ? 3'd0 : 3'd4;
    wire [2:0] msense3 = monitor_512 ? 3'd2 : 3'd6;
    // ctrl sense_in0=bit11, sense_in1=bit10, sense_in2=bit9 gate the AND.
    wire [2:0] sense_val =
        msense0 & (ctrl[11] ? msense1 : 3'b111)
                & (ctrl[10] ? msense2 : 3'b111)
                & (ctrl[9]  ? msense3 : 3'b111);
    // Control read-back: sense_out occupies bits [11:9].
    wire [7:0] ctrl_high_sense = {ctrl[15:12], sense_val, ctrl[8]};

    // bpp / pixel mode from RAMDAC control field (bits [4:1])
    wire [3:0] rmode = ramdac_ctrl[4:1];
    // Map to the 2-bit pipeline mode (0=1bpp,1=2bpp,2=4bpp,3=8bpp).
    wire [1:0] mode = (rmode == 4'h0) ? 2'd0 :
                      (rmode == 4'h4) ? 2'd1 :
                      (rmode == 4'h8) ? 2'd2 : 2'd3;

    // ========================================================================
    // Pixel clock (fractional accumulator). clk here is THIS core's clk_sys =
    // 32.5 MHz; the modulus is that clock in kHz, so the increment is the
    // pixel rate in kHz exactly:
    //   640x480 13": 31.360 MHz on the 896x525 raster below = 66.666 Hz, the
    //                Apple 13" refresh (a real 8*24 does 30.24 MHz on 864x525
    //                = 66.667 Hz; we keep the wider heritage raster and match
    //                REFRESH, not dot clock)
    //   512x384 12": 15.667 MHz on 640x407 = 60.147 Hz (the Apple 12" RGB
    //                rate)
    // History (2026-07-15 clock audit): the modulus was 31334 — carried from
    // lbmactwo, whose clk_sys IS 31.3344 MHz. On our 32.5 MHz that scanned
    // +3.72% fast: 512x384 refreshed at 62.4 Hz instead of 60.15 (640x480
    // happened to land on 66.68 Hz because the wide 896-dot raster nearly
    // cancelled the error).
    // ========================================================================
    wire [15:0] clk_video_inc = monitor_512 ? 16'd15667 : 16'd31360;
    reg [15:0] clk_video_acc;
    reg clk_video_en;
    always @(posedge clk) begin
        if (reset) begin
            clk_video_acc <= 16'd0;
            clk_video_en <= 1'b0;
        end else begin
            if (clk_video_acc + clk_video_inc >= 16'd32500) begin
                clk_video_acc <= clk_video_acc + clk_video_inc - 16'd32500;
                clk_video_en <= 1'b1;
            end else begin
                clk_video_acc <= clk_video_acc + clk_video_inc;
                clk_video_en <= 1'b0;
            end
        end
    end
    assign vga_clk = clk;
    assign ce_pixel = clk_video_en;

    // ========================================================================
    // Video timing, selected by monitor_512:
    //   640x480 (Macintosh 14" hi-res): 896x525 total @ 30.24 MHz
    //   512x384 (Macintosh 12" RGB):    640x407 total @ 15.6672 MHz
    //     (24.48 kHz / 60.15 Hz — the Apple 12" RGB scan rates)
    // ========================================================================
    wire [10:0] h_total      = monitor_512 ? 11'd640 : 11'd896;
    wire [10:0] h_res        = monitor_512 ? 11'd512 : 11'd640;
    wire [10:0] v_total      = monitor_512 ? 11'd407 : 11'd525;
    wire [10:0] v_res        = monitor_512 ? 11'd384 : 11'd480;
    wire [10:0] h_sync_start = monitor_512 ? 11'd528 : 11'd672;   // res + front porch
    wire [10:0] h_sync_end   = monitor_512 ? 11'd560 : 11'd736;   // + sync width
    wire [10:0] v_sync_start = monitor_512 ? 11'd385 : 11'd483;
    wire [10:0] v_sync_end   = monitor_512 ? 11'd388 : 11'd486;

    reg [10:0] h_cnt;
    reg [10:0] v_cnt;
    reg vga_hs_reg, vga_vs_reg;
    reg blanking;

    // Active-low vertical phases. The declaration ROM polls bit 2 for VSYNC.
    wire [3:0] vertical_phase = (v_cnt < v_res)        ? 4'hE :
                                (v_cnt < v_sync_start) ? 4'h7 :
                                (v_cnt < v_sync_end)   ? 4'hB : 4'hD;
    wire [7:0] beam_status = {2'b00, h_cnt >= h_res, 1'b0, vertical_phase};

    always @(posedge clk) begin
        if (reset) begin
            h_cnt <= 11'd0;
            v_cnt <= 11'd0;
            vga_hs_reg <= 1'b1;
            vga_vs_reg <= 1'b1;
            blanking <= 1'b1;
        end else if (clk_video_en) begin
            if (h_cnt >= h_total - 11'd1) begin
                h_cnt <= 11'd0;
                if (v_cnt >= v_total - 11'd1)
                    v_cnt <= 11'd0;
                else
                    v_cnt <= v_cnt + 11'd1;
            end else begin
                h_cnt <= h_cnt + 11'd1;
            end
            vga_hs_reg <= ~(h_cnt >= h_sync_start && h_cnt < h_sync_end);
            vga_vs_reg <= ~(v_cnt >= v_sync_start && v_cnt < v_sync_end);
            blanking <= (h_cnt >= h_res) || (v_cnt >= v_res);
        end
    end

    // One pixel late, to match the registered CLUT read.
    reg hs_out, vs_out, de_out;
    always @(posedge clk) begin
        if (reset) begin
            hs_out <= 1'b1;
            vs_out <= 1'b1;
            de_out <= 1'b0;
        end else if (clk_video_en) begin
            hs_out <= vga_hs_reg;
            vs_out <= vga_vs_reg;
            de_out <= ~blanking;
        end
    end
    assign vga_hs = hs_out;
    assign vga_vs = vs_out;
    assign vga_blank = de_out;  // active-high DE

    // ========================================================================
    // VBL interrupt — Snow fires a 60 Hz vblank IRQ when enabled.
    // We use the real beam: pulse one scanline before vblank.
    // ========================================================================
    reg irq_active;
    reg irq_clear;
    wire vbl_pulse = clk_video_en && (h_cnt == 0) && (v_cnt == v_res - 11'd1);
    always @(posedge clk) begin
        if (reset) begin
            irq_active <= 1'b0;
            nmrq_n <= 1'b1;
        end else begin
            if (vbl_pulse && vblank_enable)
                irq_active <= 1'b1;
            if (irq_clear)
                irq_active <= 1'b0;
            nmrq_n <= ~irq_active;
        end
    end

    // ========================================================================
    // Scanout VRAM address calculation
    //   fb_byte = base_reg*32 + v*stride_bytes + h_byte
    // Packed mode doubles both register units.
    // ========================================================================
    wire [24:0] base_bytes   = {base_reg[19:0], 5'b00000};   // * 32
    wire [13:0] stride_bytes = {stride_reg[11:0], 2'b00};    // * 4

    wire [9:0] h_byte =
        (mode == 2'd0) ? {3'd0, h_cnt[9:3]} :     // 1bpp: h/8
        (mode == 2'd1) ? {2'd0, h_cnt[9:2]} :     // 2bpp: h/4
        (mode == 2'd2) ? {1'd0, h_cnt[9:1]} :     // 4bpp: h/2
                         h_cnt[9:0];              // 8bpp: h

    wire [24:0] v_byte_offset  = v_cnt[9:0] * stride_bytes;
    wire [24:0] fetch_byte_addr = base_bytes + v_byte_offset + {15'd0, h_byte};
    wire [23:0] fetch_word_addr = fetch_byte_addr[24:1];
    wire fetch_byte_sel = fetch_byte_addr[0];

    assign vram_scan_addr = VRAM_BASE + {1'b0, fetch_word_addr};
    assign vram_scan_rd   = clk_video_en;

    wire [15:0] pixel_word;
    wire scan_pixel_valid;
    wire direct = DDR_VRAM && rmode == 4'hd;
    wire [23:0] packed_color;
    wire [15:0] ddr_din;
    wire ddr_ready;
    generate if (!DDR_VRAM) begin : no_ddr
        assign {ddr_count, ddr_be, ddr_addr, ddr_write, ddr_rd, ddr_we} = 111'd0;
        assign {packed_color, ddr_din, ddr_ready} = 41'd0;
    end endgenerate
    reg port_rd_r, port_wr_r;
    generate if (DDR_VRAM) begin : ddr_scan
        wire [10:0] next_row = v_cnt >= v_total - 11'd1 ? 11'd0 : v_cnt + 11'd1;
        wire [25:0] offset = {1'b0, base_bytes} + next_row * {12'd0, stride_bytes};
        wire [26:0] start_byte = direct ? {offset, 1'b0} : {1'b0, offset};
        wire [10:0] bytes = direct ? h_res + (h_res << 1) : h_res >> (2'd3 - mode);
        wire [10:0] index_byte = direct ? h_cnt + (h_cnt << 1) : {1'b0, h_byte};
        wire [23:0] pixel;
        assign packed_color = pixel;
        assign pixel_word = {2{pixel[7:0]}};
        assign {scan_valid, scan_urgent, scan_addr} = 28'd0;

        mdc_ddr memory (
            .clk(clk), .reset(reset),
            .cpu_addr(vram_addr[18:0]), .cpu_data(vram_dout), .cpu_ds(ext_ds),
            .cpu_rd(port_rd_r), .cpu_wr(port_wr_r), .cpu_ready(ddr_ready), .cpu_result(ddr_din),
            .line_start(clk_video_en && h_cnt == 0 && next_row < v_res),
            .line_end(clk_video_en && h_cnt >= h_total - 11'd1),
            .line_addr(start_byte), .line_bytes(bytes),
            .geometry({monitor_512, direct, mode, base_reg[19:0], stride_reg[11:0]}),
            .pixel_en(clk_video_en), .pixel_index(index_byte), .direct(direct),
            .pixel(pixel), .pixel_valid(scan_pixel_valid), .misses(scan_misses),
            .ddr_busy(ddr_busy), .ddr_valid(ddr_valid), .ddr_data(ddr_data),
            .ddr_count(ddr_count), .ddr_be(ddr_be), .ddr_addr(ddr_addr),
            .ddr_write(ddr_write), .ddr_rd(ddr_rd), .ddr_we(ddr_we)
        );
    end else if (SDRAM_VRAM) begin : sdram_scan
        wire [10:0] next_row = v_cnt >= v_total - 11'd1 ? 11'd0 : v_cnt + 11'd1;
        wire [25:0] row_word = {2'b00, base_bytes[24:1]} +
                               next_row * {13'd0, stride_bytes[13:1]};
        wire [8:0] visible_words = (mode == 2'd0) ? h_res[10:4] :
                                   (mode == 2'd1) ? h_res[10:3] :
                                   (mode == 2'd2) ? h_res[10:2] : h_res[9:1];
        wire [25:0] remaining = (row_word < TOTAL_WORDS) ? TOTAL_WORDS - row_word : 26'd0;
        wire [8:0] line_words = (remaining < visible_words) ? remaining[8:0] : visible_words;
        wire [34:0] geometry = {monitor_512, mode, base_reg[19:0], stride_reg[11:0]};

        mdc_vram_scan line_buffer (
            .clk(clk), .reset(reset), .clk_mem(clk_mem), .scan_reset(scan_reset),
            .line_request(clk_video_en && h_cnt == 0 && next_row < v_res),
            .line_end(clk_video_en && h_cnt >= h_total - 11'd1),
            .line_visible(next_row < v_res), .line_row(next_row),
            .line_word(row_word[18:0]), .line_words(line_words),
            .geometry(geometry), .monitor_512(monitor_512),
            .pixel_en(clk_video_en), .pixel_index(h_byte[9:1]),
            .pixel_word(pixel_word), .pixel_valid(scan_pixel_valid), .misses(scan_misses),
            .scan_valid(scan_valid), .scan_urgent(scan_urgent), .scan_addr(scan_addr),
            .scan_ready(scan_ready), .scan_beat_valid(scan_beat_valid),
            .scan_data(scan_data), .scan_done(scan_done)
        );
    end else begin : bram_scan
        assign pixel_word = vram_scan_data;
        assign scan_pixel_valid = 1'b1;
        assign {scan_valid, scan_urgent, scan_addr, scan_misses} = 44'd0;
    end endgenerate

    // ========================================================================
    // SDRAM/BRAM state machine — CPU access only (scanout uses port B)
    // ========================================================================
    localparam S_IDLE              = 4'd0;
    localparam S_CPU_WRITE         = 4'd3;
    localparam S_CPU_WRITE_WAIT    = 4'd4;
    localparam S_CPU_READ          = 4'd5;
    localparam S_CPU_READ_WAIT     = 4'd6;
    localparam S_CPU_RMW_READ      = 4'd7;
    localparam S_CPU_RMW_READ_WAIT = 4'd8;
    localparam S_CPU_RMW_WRITE     = 4'd9;
    localparam S_PK_ISSUE          = 4'd10;  // packed aperture: raise strobe
    localparam S_PK_WAIT           = 4'd11;  // packed aperture: wait ready

    reg [3:0] state;
    reg [15:0] cpu_write_data;
    reg [15:0] cpu_write_merged;
    reg [1:0]  cpu_write_strobes;

    wire [19:0] cpu_vram_word = local_addr[20:1];  // byte addr -> word addr (2MB)

    // BRAM/cold-tail steer: one FSM, two targets. ext_sel_r is latched at
    // cycle accept; the FSM's generic rd/wr/ready plumbing fans out to
    // whichever port owns the word. RMW partial writes work identically
    // over both (read-merge-write through the same mux).
    reg  ext_sel_r;
    assign vram_rd = port_rd_r & ~ext_sel_r;
    assign vram_wr = port_wr_r & ~ext_sel_r;
    assign ext_rd  = port_rd_r & ext_sel_r & !DDR_VRAM;
    assign ext_wr  = port_wr_r & ext_sel_r & !DDR_VRAM;
    localparam EXTERNAL_VRAM = SDRAM_VRAM || DDR_VRAM;
    assign ext_ds  = EXTERNAL_VRAM ? cpu_write_strobes : 2'b11;
    wire        port_ready = DDR_VRAM ? ddr_ready : ext_sel_r ? ext_ready : vram_ready;
    wire [15:0] port_din   = DDR_VRAM ? ddr_din : ext_sel_r ? ext_din   : vram_din;

    // Packed-RGB aperture (ctrl bit 2, MAME nubus_48gc.cpp rgb_pack/unpack):
    // aperture longword p is one pixel stored as bytes 3p+0/1/2 = R/G/B, so
    // the CPU view spans ~$155555 of the 1MB card. On the 16-bit bus, half 0
    // = {X,R} (X dropped on write, reads $00) and half 1 = {G,B}; each half
    // is 0-2 byte-strobed ops, a same-word G/B pair one full-word op. Bytes
    // past 1MB drop on write and read $FF. Both external backends support byte strobes.
    wire pack_mode = EXTERNAL_VRAM && ctrl[2];
    wire [18:0] pk_pixel = local_addr[20:2];
    wire [20:0] pk_b0 = {2'd0, pk_pixel} + {1'd0, pk_pixel, 1'b0};  // R = 3p
    wire [20:0] pk_b1 = pk_b0 + 21'd1;                                // G
    wire [20:0] pk_b2 = pk_b0 + 21'd2;                                // B
    reg        pk_we;        // current op is a write
    reg        pk_second;    // a second op is queued
    reg        pk_full;      // read: take the whole word (same-word G,B)
    reg        pk_take_hi;   // read: byte is port_din's high lane
    reg        pk_put_hi;    // read: byte goes to data_out[15:8]
    reg [19:0] pk_word2;     // second op: storage word, strobes, data
    reg [1:0]  pk_ds2;
    reg [15:0] pk_data2;
    reg        pk_take_hi2, pk_put_hi2;

    // NuBus ack timing
    reg [2:0] ack_delay;
    reg rom_read_pending;
    reg [31:0] ack_addr;
    reg [15:0] ack_data_in;
    reg [1:0]  ack_uds_lds;
    reg ack_rw_n;
    wire bus_key_changed = (addr != ack_addr) ||
                           (!rw_n && data_in != ack_data_in) ||
                           (uds_lds != ack_uds_lds) ||
                           (rw_n != ack_rw_n);

    // ---- Register read (combinational byte reader) -------------------------
    function automatic [7:0] rd_reg_byte(input [15:0] ba);
        begin
            if      (ba == 16'h0002) rd_reg_byte = ctrl_high_sense;
            else if (ba == 16'h0003) rd_reg_byte = ctrl[7:0];
            else if (ba == 16'h0008) rd_reg_byte = base_reg[31:24];
            else if (ba == 16'h0009) rd_reg_byte = base_reg[23:16];
            else if (ba == 16'h000A) rd_reg_byte = base_reg[15:8];
            else if (ba == 16'h000B) rd_reg_byte = base_reg[7:0];
            else if (ba == 16'h000C) rd_reg_byte = stride_reg[31:24];
            else if (ba == 16'h000D) rd_reg_byte = stride_reg[23:16];
            else if (ba == 16'h000E) rd_reg_byte = stride_reg[15:8];
            else if (ba == 16'h000F) rd_reg_byte = stride_reg[7:0];
            else if (ba == 16'h0200) rd_reg_byte = palette_addr[31:24];
            else if (ba == 16'h0201) rd_reg_byte = palette_addr[23:16];
            else if (ba == 16'h0202) rd_reg_byte = palette_addr[15:8];
            else if (ba == 16'h0203) rd_reg_byte = palette_addr[7:0];
            else if (ba == 16'h020B) rd_reg_byte = ramdac_ctrl;
            else if (ba == 16'h01C3) rd_reg_byte = beam_status;
            else rd_reg_byte = 8'h00;  // includes 0x01C4-0x01CF (must read 0)
        end
    endfunction

    // ---- Register write (one byte lane) ------------------------------------
    task automatic wr_reg_byte(input [15:0] ba, input [7:0] v);
        begin
            case (ba)
                16'h0002: begin ctrl[15:8] <= v; ctrl[15] <= 1'b0; end
                16'h0003: begin ctrl[7:0]  <= v; ctrl[15] <= 1'b0; end
                16'h0008: base_reg[31:24]   <= v;
                16'h0009: base_reg[23:16]   <= v;
                16'h000A: base_reg[15:8]    <= v;
                16'h000B: base_reg[7:0]     <= v;
                16'h000C: stride_reg[31:24] <= v;
                16'h000D: stride_reg[23:16] <= v;
                16'h000E: stride_reg[15:8]  <= v;
                16'h000F: stride_reg[7:0]   <= v;
                // CRTC VBL control: the REGISTER is the 32-bit long at $13C,
                // but its meaningful low byte arrives on byte lane 3 = byte
                // address $13F (MAME crtc_w: `data &= 0xffff`, bit1 = VBL
                // disable). Decoding byte $13C caught the long's byte 0
                // (always $00) instead: PrimaryInit's DISABLE write ($06,
                // bit1=1) decoded as v=$00 -> ~v[1] ENABLED the VBL, the
                // card interrupted every frame with no handler installed,
                // pseudoVIA reg2 stuck at $5F (slot $E pending), and the
                // POST identity check's reg2 fingerprint sad-Macced $0F/$33
                // (root cause #8, 2026-07-12 — the REAL "unserviceable slot
                // interrupt" the minor code $33 = SysError 51 named all
                // along).
                16'h013F: vblank_enable <= ~v[1];        // enable when bit1==0
                16'h0148: irq_clear <= 1'b1;             // IRQ clear
                16'h0200: palette_addr[31:24] <= v;
                16'h0201: palette_addr[23:16] <= v;
                16'h0202: palette_addr[15:8]  <= v;
                16'h0203: begin
                    palette_addr[7:0] <= v;
                    pal_cnt <= 2'd0;
                end
                16'h0207: begin
                    // palette byte sequence: R, G, B -> commit on 3rd
                    if (pal_cnt == 2'd2) begin
                        clut_we <= 1'b1;
                        clut_waddr <= palette_addr[7:0];
                        clut_wdata <= {v, pal_wr[31:16]}; // {B,G,R}
                        pal_wr <= 32'd0;
                        palette_addr <= palette_addr + 32'd1;
                        pal_cnt <= 2'd0;
                    end else begin
                        pal_wr <= {v, pal_wr[31:8]};
                        pal_cnt <= pal_cnt + 2'd1;
                    end
                end
                16'h020B: ramdac_ctrl <= v;
                default: ;
            endcase
        end
    endtask

    // ========================================================================
    // Main state machine
    // ========================================================================
    always @(posedge clk) begin
        irq_clear <= 1'b0;
        clut_we <= 1'b0;

        if (reset) begin
            state <= S_IDLE;
            port_rd_r <= 1'b0;
            port_wr_r <= 1'b0;
            ext_sel_r <= 1'b0;
            vram_addr <= 25'd0;
            vram_dout <= 16'd0;
            cpu_write_data <= 16'd0;
            cpu_write_merged <= 16'd0;
            cpu_write_strobes <= 2'b00;
            pk_we <= 1'b0; pk_second <= 1'b0; pk_full <= 1'b0;
            pk_take_hi <= 1'b0; pk_put_hi <= 1'b0;
            pk_word2 <= 20'd0; pk_ds2 <= 2'b00; pk_data2 <= 16'd0;
            pk_take_hi2 <= 1'b0; pk_put_hi2 <= 1'b0;
            ack_n <= 1'b1;
            ack_delay <= 3'd0;
            rom_read_pending <= 1'b0;
            ack_addr <= 32'd0;
            ack_data_in <= 16'd0;
            ack_uds_lds <= 2'b00;
            ack_rw_n <= 1'b1;
            data_out <= 16'd0;
            // ctrl RESET VALUE $0002 — NOT zero. The low ctrl bits are the
            // card's VRAM configuration STRAPS (bit0 = RAM chip density
            // 128k/256k, bit1 = undocumented strap, SET on the real card:
            // MAME jmfb device_reset m_control=0x0002). PrimaryInit's first
            // action is a ctrl read (MAME golden: $0C02) and it BRANCHES on
            // these straps to pick the VRAM layout and prune the video mode
            // sResources; answering $0C00 sent it down the wrong path and
            // the Slot Manager's later mode-record hunt died smRecNotFnd =
            // sad Mac $0F/$33 (root cause #5, 2026-07-12 — survived the A0,
            // lane, VRAM-size and PRAM fixes because the strap, not the
            // probed size, selects the config).
            ctrl <= 16'h0002;
            base_reg <= 32'd0;
            stride_reg <= 32'd0;
            ramdac_ctrl <= 8'd0;
            palette_addr <= 32'd0;
            pal_wr <= 32'd0;
            pal_cnt <= 2'd0;
            vblank_enable <= 1'b0;
        end else begin
            if (ack_delay > 3'd0)
                ack_delay <= ack_delay - 3'd1;
            if (ack_delay == 3'd1)
                ack_n <= 1'b0;

            // AS-rise ack release, hoisted out of S_IDLE (2026-08-16 posted
            // writes): with write acks issued at ACCEPT, the FSM can still be
            // in a commit state when the CPU ends its cycle — the release
            // must not wait for S_IDLE or back-to-back writes pay a dead
            // re-arm clock. Runs after the countdown so its ack_delay <= 0
            // wins the edge; accept (needs !cpu_as_n) and release (needs
            // cpu_as_n) are mutually exclusive, and `select` is AS-gated so
            // the S_IDLE bus_key_changed release below can't fire same-edge.
            if (cpu_as_n && !ack_n) begin
                ack_n <= 1'b1;
                ack_delay <= 3'd0;
            end

            case (state)
                S_IDLE: begin
                    port_rd_r <= 1'b0;
                    port_wr_r <= 1'b0;

                    if (select && in_our_slot && !ack_n && ack_delay == 3'd0 && bus_key_changed) begin
                        ack_n <= 1'b1;
                    end

                    if (!cpu_as_n && select && in_our_slot && ack_n && ack_delay == 3'd0) begin
                        ack_addr <= addr;
                        ack_data_in <= data_in;
                        ack_uds_lds <= uds_lds;
                        ack_rw_n <= rw_n;

                        // ---- packed-RGB VRAM write ----
                        if (!rw_n && addr_is_vram && pack_mode) begin
                            pk_we <= 1'b1;
                            pk_full <= 1'b0;
                            pk_second <= 1'b0;
                            ext_sel_r <= 1'b1;
                            if (!local_addr[1]) begin
                                // {X,R}: X dropped, R -> byte 3p
                                if (uds_lds[0] && !pk_b0[20]) begin
                                    vram_addr <= VRAM_BASE + {5'd0, pk_b0[20:1]};
                                    vram_dout <= {data_in[7:0], data_in[7:0]};
                                    cpu_write_strobes <= pk_b0[0] ? 2'b01 : 2'b10;
                                    state <= S_PK_ISSUE;
                                end else
                                    ack_delay <= 3'd2;
                            end else if (uds_lds == 2'b11 && !pk_b1[0] && !pk_b1[20]) begin
                                // G even: G and B share one word
                                vram_addr <= VRAM_BASE + {5'd0, pk_b1[20:1]};
                                vram_dout <= data_in;
                                cpu_write_strobes <= 2'b11;
                                state <= S_PK_ISSUE;
                            end else if (uds_lds[1] && !pk_b1[20]) begin
                                // G now, B (if strobed and in range) next
                                vram_addr <= VRAM_BASE + {5'd0, pk_b1[20:1]};
                                vram_dout <= {data_in[15:8], data_in[15:8]};
                                cpu_write_strobes <= pk_b1[0] ? 2'b01 : 2'b10;
                                pk_second <= uds_lds[0] && !pk_b2[20];
                                pk_word2 <= pk_b2[20:1];
                                pk_ds2 <= pk_b2[0] ? 2'b01 : 2'b10;
                                pk_data2 <= {data_in[7:0], data_in[7:0]};
                                state <= S_PK_ISSUE;
                            end else if (uds_lds[0] && !pk_b2[20]) begin
                                // B only
                                vram_addr <= VRAM_BASE + {5'd0, pk_b2[20:1]};
                                vram_dout <= {data_in[7:0], data_in[7:0]};
                                cpu_write_strobes <= pk_b2[0] ? 2'b01 : 2'b10;
                                state <= S_PK_ISSUE;
                            end else
                                ack_delay <= 3'd2;
                        end
                        // ---- packed-RGB VRAM read ----
                        else if (rw_n && addr_is_vram && pack_mode) begin
                            pk_we <= 1'b0;
                            pk_full <= 1'b0;
                            pk_second <= 1'b0;
                            ext_sel_r <= 1'b1;
                            if (!local_addr[1]) begin
                                // {X,R}: X reads $00, R from byte 3p
                                data_out <= 16'h00FF;
                                if (!pk_b0[20]) begin
                                    vram_addr <= VRAM_BASE + {5'd0, pk_b0[20:1]};
                                    pk_take_hi <= !pk_b0[0];
                                    pk_put_hi <= 1'b0;
                                    state <= S_PK_ISSUE;
                                end else
                                    ack_delay <= 3'd2;
                            end else begin
                                data_out <= 16'hFFFF;
                                if (!pk_b1[0] && !pk_b1[20]) begin
                                    // same word: {G,B} verbatim
                                    vram_addr <= VRAM_BASE + {5'd0, pk_b1[20:1]};
                                    pk_full <= 1'b1;
                                    state <= S_PK_ISSUE;
                                end else if (!pk_b1[20]) begin
                                    // G = low lane of its word, B = high
                                    // lane of the next
                                    vram_addr <= VRAM_BASE + {5'd0, pk_b1[20:1]};
                                    pk_take_hi <= 1'b0;
                                    pk_put_hi <= 1'b1;
                                    pk_second <= !pk_b2[20];
                                    pk_word2 <= pk_b2[20:1];
                                    pk_take_hi2 <= 1'b1;
                                    pk_put_hi2 <= 1'b0;
                                    state <= S_PK_ISSUE;
                                end else
                                    ack_delay <= 3'd2;
                            end
                        end
                        // ---- VRAM write (raw, no inversion) ----
                        // word < VRAM_WORDS -> BRAM; < TOTAL_WORDS -> cold
                        // tail (ext port); beyond -> ack-and-drop as before.
                        else if (!rw_n && addr_is_vram) begin
                            if (cpu_vram_word < TOTAL_WORDS) begin
                                ext_sel_r <= EXTERNAL_VRAM || (cpu_vram_word >= VRAM_WORDS);
                                vram_addr <= VRAM_BASE + {5'd0, cpu_vram_word};
                                cpu_write_data <= data_in;
                                cpu_write_strobes <= uds_lds;
                                // POSTED WRITE (2026-08-16, ladder #3): ack at
                                // ACCEPT — the commit (S_CPU_WRITE / RMW chain)
                                // runs in the background while the CPU finishes
                                // its cycle. Ordering is free: accepts happen
                                // only in S_IDLE, so any subsequent read or
                                // write waits until this commit finished (the
                                // PrimaryInit write-$AAAAAAAA-read-back sizing
                                // probe stays correct). Write data/strobes are
                                // latched HERE, so the bus moving on is safe.
                                // Previously the ack came from
                                // S_CPU_WRITE_WAIT after port_ready — the CPU
                                // paid the whole commit latency on every
                                // QuickDraw store (the dominant term of the
                                // video-benchmark gap).
                                ack_delay <= 3'd2;
                                if (uds_lds == 2'b11 || (EXTERNAL_VRAM && uds_lds != 2'b00)) begin
                                    cpu_write_merged <= data_in;
                                    vram_dout <= data_in;
                                    state <= S_CPU_WRITE;
                                end else if (uds_lds != 2'b00) begin
                                    state <= S_CPU_RMW_READ;
                                end
                            end else begin
                                ack_delay <= 3'd2;
                            end
                        end
                        // ---- VRAM read (raw) ----
                        else if (rw_n && addr_is_vram) begin
                            if (cpu_vram_word < TOTAL_WORDS) begin
                                ext_sel_r <= EXTERNAL_VRAM || (cpu_vram_word >= VRAM_WORDS);
                                vram_addr <= VRAM_BASE + {5'd0, cpu_vram_word};
                                state <= S_CPU_READ;
                            end else begin
                                data_out <= 16'hFFFF;
                                ack_delay <= 3'd2;
                            end
                        end
                        // ---- Register write ----
                        else if (!rw_n && addr_is_regs) begin
                            if (uds_lds[1]) wr_reg_byte({addr[15:1], 1'b0}, data_in[15:8]);
                            if (uds_lds[0]) wr_reg_byte({addr[15:1], 1'b1}, data_in[7:0]);
                            ack_delay <= 3'd2;
                        end
                        // ---- Register read ----
                        else if (rw_n && addr_is_regs) begin
                            data_out <= {rd_reg_byte({addr[15:1], 1'b0}),
                                         rd_reg_byte({addr[15:1], 1'b1})};
                            ack_delay <= 3'd2;
                        end
                        // ---- ROM read (lane 3, not inverted) ----
                        else if (rw_n && addr_is_rom) begin
                            ack_delay <= 3'd3;
                            rom_read_pending <= 1'b1;
                        end
                        // ---- everything else: ack, return open bus ----
                        else if (rw_n) begin
                            data_out <= 16'hFFFF;
                            ack_delay <= 3'd2;
                        end
                        else begin
                            ack_delay <= 3'd2;
                        end

                    end else if ((!select || cpu_as_n) && !ack_n) begin
                        ack_n <= 1'b1;
                        ack_delay <= 3'd0;
                    end
                end

                S_CPU_WRITE: begin
                    port_wr_r <= 1'b1;
                    state <= S_CPU_WRITE_WAIT;
                end

                S_CPU_WRITE_WAIT: begin
                    // Posted: the ack for this write went out at accept —
                    // just retire the commit and free the FSM for the next
                    // accept (which is what actually paces back-to-back
                    // writes now: BRAM commits finish well inside one CPU
                    // bus cycle, cold-tail SDRAM commits stall the NEXT
                    // access at accept, exactly like the old pre-ack stall
                    // but one access later).
                    if (port_ready) begin
                        port_wr_r <= 1'b0;
                        state <= S_IDLE;
                    end
                end

                S_CPU_READ: begin
                    port_rd_r <= 1'b1;
                    state <= S_CPU_READ_WAIT;
                end

                S_CPU_READ_WAIT: begin
                    if (port_ready) begin
                        data_out <= port_din;   // raw, no inversion
                        port_rd_r <= 1'b0;
                        ack_delay <= 3'd2;
                        state <= S_IDLE;
                    end
                end

                S_CPU_RMW_READ: begin
                    port_rd_r <= 1'b1;
                    state <= S_CPU_RMW_READ_WAIT;
                end

                S_CPU_RMW_READ_WAIT: begin
                    if (port_ready) begin
                        port_rd_r <= 1'b0;
                        cpu_write_merged <= {
                            cpu_write_strobes[1] ? cpu_write_data[15:8] : port_din[15:8],
                            cpu_write_strobes[0] ? cpu_write_data[7:0]  : port_din[7:0]
                        };
                        state <= S_CPU_RMW_WRITE;
                    end
                end

                S_CPU_RMW_WRITE: begin
                    vram_dout <= cpu_write_merged;
                    port_wr_r <= 1'b1;
                    state <= S_CPU_WRITE_WAIT;
                end

                S_PK_ISSUE: begin
                    if (pk_we) port_wr_r <= 1'b1;
                    else       port_rd_r <= 1'b1;
                    state <= S_PK_WAIT;
                end

                S_PK_WAIT: begin
                    if (port_ready) begin
                        port_wr_r <= 1'b0;
                        port_rd_r <= 1'b0;
                        if (!pk_we) begin
                            if (pk_full)
                                data_out <= port_din;
                            else if (pk_put_hi)
                                data_out[15:8] <= pk_take_hi ? port_din[15:8] : port_din[7:0];
                            else
                                data_out[7:0] <= pk_take_hi ? port_din[15:8] : port_din[7:0];
                        end
                        if (pk_second) begin
                            // One idle cycle between ops lets the ready of
                            // the first drop before the second is raised.
                            pk_second <= 1'b0;
                            vram_addr <= VRAM_BASE + {5'd0, pk_word2};
                            vram_dout <= pk_data2;
                            cpu_write_strobes <= pk_ds2;
                            pk_take_hi <= pk_take_hi2;
                            pk_put_hi <= pk_put_hi2;
                            state <= S_PK_ISSUE;
                        end else begin
                            ack_delay <= 3'd2;
                            state <= S_IDLE;
                        end
                    end
                end

                default: state <= S_IDLE;
            endcase

            // Latch ROM read data one cycle before ack.  Lane 3 -> D7..D0.
            if (ack_delay == 3'd2 && rom_read_pending) begin
                data_out <= rom_lane_valid ? {8'hFF, rom_rdata} : 16'hFFFF;
                rom_read_pending <= 1'b0;
            end
        end
    end

    // ========================================================================
    // Geometry trace (sim only): what base/stride the driver actually programs.
    // The BRAM framebuffer must cover base_bytes + v_res*stride_bytes; sizing it
    // to exactly the visible bytes left no room for a non-zero base.
`ifdef SIMULATION
    reg [31:0] base_d = 32'hFFFFFFFF, stride_d = 32'hFFFFFFFF;
    always @(posedge clk) begin
        if (base_reg !== base_d || stride_reg !== stride_d) begin
            $display("[MDC-GEOM] base_reg=%08x -> %0d bytes | stride_reg=%08x -> %0d bytes | need %0d bytes",
                     base_reg, {base_reg[19:0], 5'b0}, stride_reg, {stride_reg[11:0], 2'b0},
                     {base_reg[19:0], 5'b0} + 480 * {stride_reg[11:0], 2'b0});
            base_d <= base_reg; stride_d <= stride_reg;
        end
    end
`endif

    // Pixel output pipeline (raw VRAM -> index -> palette / mono)
    // ========================================================================
    reg [2:0] h_cnt_d;
    reg byte_sel_d;

    always @(posedge clk) begin
        if (clk_video_en) begin
            h_cnt_d <= h_cnt[2:0];
            byte_sel_d <= fetch_byte_sel;
        end
    end

    // Big-endian: byte_sel=0 -> [15:8], byte_sel=1 -> [7:0]
    wire [7:0] vram_byte = byte_sel_d ? pixel_word[7:0] : pixel_word[15:8];

    reg [7:0] pixel_idx;
    always @(*) begin
        pixel_idx = 8'd0;
        case (mode)
            2'd0: begin  // 1bpp
                case (h_cnt_d)
                    3'd0: pixel_idx = {7'd0, vram_byte[7]};
                    3'd1: pixel_idx = {7'd0, vram_byte[6]};
                    3'd2: pixel_idx = {7'd0, vram_byte[5]};
                    3'd3: pixel_idx = {7'd0, vram_byte[4]};
                    3'd4: pixel_idx = {7'd0, vram_byte[3]};
                    3'd5: pixel_idx = {7'd0, vram_byte[2]};
                    3'd6: pixel_idx = {7'd0, vram_byte[1]};
                    3'd7: pixel_idx = {7'd0, vram_byte[0]};
                endcase
            end
            2'd1: begin  // 2bpp
                case (h_cnt_d[1:0])
                    2'd0: pixel_idx = {6'd0, vram_byte[7:6]};
                    2'd1: pixel_idx = {6'd0, vram_byte[5:4]};
                    2'd2: pixel_idx = {6'd0, vram_byte[3:2]};
                    2'd3: pixel_idx = {6'd0, vram_byte[1:0]};
                endcase
            end
            2'd2: begin  // 4bpp
                pixel_idx = h_cnt_d[0] ? {4'd0, vram_byte[3:0]}
                                       : {4'd0, vram_byte[7:4]};
            end
            2'd3: begin  // 8bpp
                pixel_idx = vram_byte;
            end
        endcase
    end

    wire pixel_valid = !blanking && scan_pixel_valid;
    wire mono_mode = DEFAULT_MONOCHROME || monochrome;
    reg [23:0] clut_out;
    reg valid_out, mono_out;
    always @(posedge clk) begin
        if (clut_we) clut[clut_waddr] <= clut_wdata;
        if (clk_video_en) clut_out <= clut[pixel_idx];
    end
    always @(posedge clk) if (clk_video_en) begin
        valid_out <= pixel_valid;
        mono_out <= pixel_idx[0];
    end
    reg [23:0] direct_out;
    always @(posedge clk) if (clk_video_en) direct_out <= packed_color;
    wire [23:0] color = direct ? direct_out : mono_mode ? {3{mono_out ? 8'h22 : 8'hEE}} : clut_out;
    assign {vga_b, vga_g, vga_r} = valid_out ? color : 24'd0;

    // ========================================================================
    // JTAG debug exposures
    // ========================================================================
    assign dbg_video_en = (stride_reg != 32'd0);  // ROM has configured the card

    reg [15:0] vram_wr_cnt_r;
    reg [15:0] vram_fetch_cnt_r;
    reg        vram_wr_d;
    assign dbg_vram_wr_cnt    = vram_wr_cnt_r;
    assign dbg_vram_fetch_cnt = vram_fetch_cnt_r;
    always @(posedge clk) begin
        if (reset) begin
            vram_wr_cnt_r    <= 16'd0;
            vram_fetch_cnt_r <= 16'd0;
            vram_wr_d        <= 1'b0;
        end else begin
            vram_wr_d <= vram_wr;
            if (vram_wr && !vram_wr_d)
                vram_wr_cnt_r <= vram_wr_cnt_r + 16'd1;
            if (clk_video_en && !blanking)
                vram_fetch_cnt_r <= vram_fetch_cnt_r + 16'd1;
        end
    end

    // VBL IRQ assertion counter + ack counter (audio-regression diagnosis):
    //   dbg_irq_cnt   : how many times the card raised its VBL slot IRQ.  If this
    //                   is climbing during the boot/chime window, the card is
    //                   interrupting the CPU (candidate ASC-FIFO starvation).
    //   dbg_ack_cnt   : how many bus cycles the card ACKed (is it on the bus?).
    //   dbg_vblank_enable : whether the 8*24 driver has enabled VBL yet.
    reg [15:0] irq_cnt_r;
    reg [15:0] ack_cnt_r;
    reg        nmrq_d;
    reg        ack_n_d;
    assign dbg_irq_cnt = irq_cnt_r;
    assign dbg_ack_cnt = ack_cnt_r;
    assign dbg_vblank_enable = vblank_enable;
    assign dbg_state = state;
    always @(posedge clk) begin
        if (reset) begin
            irq_cnt_r <= 16'd0;
            ack_cnt_r <= 16'd0;
            nmrq_d    <= 1'b1;
            ack_n_d   <= 1'b1;
        end else begin
            nmrq_d  <= nmrq_n;
            ack_n_d <= ack_n;
            if (nmrq_d && !nmrq_n)        // falling edge: VBL IRQ asserted
                irq_cnt_r <= irq_cnt_r + 16'd1;
            if (ack_n_d && !ack_n)        // falling edge: card ACKed a cycle
                ack_cnt_r <= ack_cnt_r + 16'd1;
        end
    end

endmodule

module mdc_vram_scan (
    input clk, reset, clk_mem, scan_reset,
    input line_request, line_end, line_visible,
    input [10:0] line_row,
    input [18:0] line_word,
    input [8:0] line_words,
    input [34:0] geometry,
    input monitor_512,
    input pixel_en,
    input [8:0] pixel_index,
    output reg [15:0] pixel_word,
    output pixel_valid,
    output reg [15:0] misses,
    output scan_valid,
    output scan_urgent,
    output [25:0] scan_addr,
    input scan_ready, scan_beat_valid,
    input [15:0] scan_data,
    input scan_done
);
    (* ramstyle = "M10K, no_rw_check" *) reg [15:0] buffer [0:1023];
    reg request = 0, completed = 0, result_valid = 0;
    (* async_reg = "true" *) reg [2:0] request_sync = 0, complete_sync = 0;
    (* async_reg = "true" *) reg [1:0] result_sync = 0;
    reg [18:0] job_word;
    reg [8:0] job_words;
    reg [10:0] job_row;
    reg [34:0] job_geometry, display_geometry;
    reg job_monitor, armed, display_bank, display_valid, pixel_in_range;
    reg [8:0] display_words;
    wire mailbox_free = request == complete_sync[2];
    wire line_ready = armed && mailbox_free && result_sync[1] &&
                      job_row == line_row && job_geometry == geometry;
    assign pixel_valid = pixel_in_range && display_geometry == geometry;

    // The mailbox payload stays stable until the fill completes or resets.
    // Only the next line's bank is written, and only a complete match displays.
    always @(posedge clk) begin
        complete_sync <= {complete_sync[1:0], completed};
        result_sync <= {result_sync[0], result_valid};
        if (reset) begin
            armed <= 0;
            display_valid <= 0;
            pixel_in_range <= 0;
            misses <= 0;
        end else begin
            if (pixel_en)
                pixel_in_range <= display_valid && pixel_index < display_words;
            if (line_end) begin
                armed <= 0;
                display_valid <= line_visible && line_ready;
                if (line_visible && line_ready) begin
                    display_bank <= job_row[0];
                    display_words <= job_words;
                    display_geometry <= job_geometry;
                end else if (line_visible && line_words != 0)
                    misses <= misses + 16'd1;
            end
            if (line_request && mailbox_free && line_words != 0) begin
                job_word <= line_word;
                job_words <= line_words;
                job_row <= line_row;
                job_geometry <= geometry;
                job_monitor <= monitor_512;
                armed <= 1;
                request <= ~request;
            end
        end
    end
    always @(posedge clk) if (pixel_en)
        pixel_word <= buffer[{display_bank, pixel_index}];

    reg active = 0, in_flight = 0, urgent = 0;
    reg [15:0] chunk;
    reg [5:0] chunks;
    reg [2:0] beat, offset;
    reg [8:0] cursor, words;
    reg [11:0] clocks_left;
    reg fill_bank;
    wire [11:0] need = {1'b0, chunks, 5'b00000} + 12'd224;
    assign scan_valid = active && !in_flight;
    assign scan_urgent = urgent || (active && clocks_left <= need);
    assign scan_addr = 26'h0100000 + {7'd0, chunk, 3'b000};

    always @(posedge clk_mem) begin
        request_sync <= {request_sync[1:0], request};
        if (scan_reset) begin
            active <= 0;
            in_flight <= 0;
            urgent <= 0;
            result_valid <= 0;
            completed <= request_sync[2];
        end else if (!active && completed != request_sync[2]) begin
            active <= 1;
            urgent <= 0;
            chunk <= job_word[18:3];
            chunks <= (10'd7 + {7'd0, job_word[2:0]} + {1'b0, job_words}) >> 3;
            beat <= 0;
            offset <= job_word[2:0];
            cursor <= 0;
            words <= job_words;
            fill_bank <= job_row[0];
            // Reserve time for refresh, arbitration and mailbox crossings.
            clocks_left <= job_monitor ? 12'd2648 : 12'd1852;
        end else if (active) begin
            if (clocks_left != 0) clocks_left <= clocks_left - 12'd1;
            if (scan_urgent) urgent <= 1;
            if (scan_valid && scan_ready) in_flight <= 1;
            if (scan_beat_valid) begin
                beat <= beat + 3'd1;
                if (beat >= offset && cursor < words) cursor <= cursor + 9'd1;
            end
            if (scan_done) begin
                in_flight <= 0;
                offset <= 0;
                chunk <= chunk + 16'd1;
                chunks <= chunks - 6'd1;
                if (chunks == 1) begin
                    active <= 0;
                    urgent <= 0;
                    result_valid <= 1;
                    completed <= request_sync[2];
                end
            end
        end
    end
    always @(posedge clk_mem)
        if (!scan_reset && active && scan_beat_valid && beat >= offset && cursor < words)
            buffer[{fill_bank, cursor}] <= scan_data;
endmodule
