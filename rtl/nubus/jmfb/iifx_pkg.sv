package iifx_pkg;
	localparam logic [28:0] DDR3_VRAM_WORD_BASE = 29'h0480_0000; // 0x2400_0000 (1 MB NuBus 8-24 VRAM)
	localparam logic [28:0] DDR3_ROM_WORD_BASE  = 29'h0490_0000; // 0x2480_0000 (512 KB System ROM)
	localparam logic [28:0] DDR3_FLP0_WORD_BASE = 29'h0492_0000; // 0x2490_0000 (2 MB FDHD Drive 1 cache)
	localparam logic [28:0] DDR3_FLP1_WORD_BASE = 29'h0496_0000; // 0x24B0_0000 (2 MB FDHD Drive 2 cache)
	localparam logic [2:0] MON_13_640x480   = 3'd0; // Direct sense 110 (66.7 Hz RGB, 1-24 bpp)
	localparam logic [2:0] MON_16_832x624   = 3'd1; // Ext sense 10_11_01 ($2D, 75 Hz RGB, 1-8 bpp)
	localparam logic [2:0] MON_21_1152x870  = 3'd2; // Direct sense 000 (75 Hz Two-Page RGB, 1-8 bpp)
	localparam logic [2:0] MON_15_640x870BW = 3'd3; // Direct sense 001 (75 Hz Portrait B&W, 1-8 bpp)
	localparam logic [2:0] MON_12_512x384   = 3'd4; // Direct sense 010 (60.15 Hz RGB, 1-24 bpp)
	localparam logic [2:0] MON_21_1152x870B = 3'd5; // Direct sense 011 (75 Hz Two-Page B&W, 1-8 bpp)
	localparam logic [2:0] MON_NTSC_640x480 = 3'd6; // Direct sense 100 (59.94 Hz Interlaced, 1-24 bpp)
	localparam logic [2:0] MON_PAL_768x576  = 3'd7; // Ext sense 00_00_00 ($00, 50 Hz Interlaced)
endpackage
