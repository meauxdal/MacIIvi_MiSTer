// Stand-ins for the PLLs, the HPS and the SDRAM clock pin. The clocks come
// from tb_top's ports so that all of them change in the same step.
module bench_pll (
	output wire outclk_0, outclk_1, outclk_2,
	output wire locked
);
	assign outclk_0 = tb_top.c65;
	assign outclk_1 = tb_top.c32;
	assign outclk_2 = tb_top.c16;
	reg [7:0] n = 0;
	always @(posedge tb_top.c32) if (!(&n)) n <= n + 1'd1;
	assign locked = &n;
endmodule

module pll (input refclk, input rst, output outclk_0, outclk_1, outclk_2, locked);
	bench_pll p (.*);
endmodule

module pll_iivi030 (input refclk, output outclk_0, outclk_1, outclk_2, locked);
	bench_pll p (.*);
endmodule

module pll_video (
	input refclk, rst, output outclk_0, locked,
	input [63:0] reconfig_to_pll, output [63:0] reconfig_from_pll
);
	assign outclk_0 = tb_top.cvid;
	assign locked = 1'b1;
	assign reconfig_from_pll = 0;
endmodule

module pll_cfg (
	input mgmt_clk, mgmt_reset, output mgmt_waitrequest, input mgmt_read,
	output [31:0] mgmt_readdata, input mgmt_write, input [5:0] mgmt_address,
	input [31:0] mgmt_writedata,
	output [63:0] reconfig_to_pll, input [63:0] reconfig_from_pll
);
	assign {mgmt_waitrequest, mgmt_readdata, reconfig_to_pll} = 0;
endmodule

module altddio_out #(
	parameter extend_oe_disable = "", intended_device_family = "",
	invert_output = "", lpm_hint = "", lpm_type = "", oe_reg = "",
	power_up_high = "", width = 1
) (
	input [width-1:0] datain_h, datain_l,
	input outclock, aclr, aset, oe, outclocken, sclr, sset,
	output [width-1:0] dataout
);
	assign dataout = {width{~outclock}};
endmodule

// Loads the three boot ROMs, then reports no PRAM image. boot0 is already in
// the SDRAM model; only its first words come this way. +status=<hex> sets the
// options, and +then=<hex> +at=<clk> changes them later with Apply and reset.
module hps_io #(
	parameter CONF_STR = "", WIDE = 0, VDNUM = 1
) (
	input clk_sys, inout [45:0] HPS_BUS,
	output [1:0] buttons, output reg [127:0] status,
	input info_req, input [7:0] info, input [15:0] status_menumask,
	output [15:0] sdram_sz,
	input [31:0] sd_lba [VDNUM], input [VDNUM-1:0] sd_rd, sd_wr,
	output reg [VDNUM-1:0] sd_ack, output [12:0] sd_buff_addr,
	output [15:0] sd_buff_dout, input [15:0] sd_buff_din [VDNUM],
	output sd_buff_wr, output reg [VDNUM-1:0] img_mounted,
	output [63:0] img_size, output img_readonly,
	input [5:0] sd_blk_cnt [VDNUM],
	output reg ioctl_download, output reg [15:0] ioctl_index,
	output reg ioctl_wr, output reg [26:0] ioctl_addr,
	output reg [15:0] ioctl_dout, input ioctl_wait, new_vmode,
	output [32:0] TIMESTAMP, output [10:0] ps2_key,
	input [2:0] ps2_kbd_led_use, ps2_kbd_led_status,
	output [24:0] ps2_mouse, output [7:0] uart_mode
);
	assign {buttons, sd_buff_addr, sd_buff_dout, sd_buff_wr, img_size,
	        img_readonly, TIMESTAMP, ps2_key, ps2_mouse, uart_mode} = 0;
	assign sdram_sz = 16'h8002;

	reg [7:0] rom [0:32767];
	integer fd, got, stage = 0, wait_n = 4000, last = 0;
	reg [127:0] cfg;
	reg [127:0] later;
	integer clks = 0, at = 0;
	initial if (!$value$plusargs("then=%h", later) || !$value$plusargs("at=%d", at)) at = 0;
	always @(posedge clk_sys) if (at != 0) begin
		clks <= clks + 1;
		if (clks == at) status <= later;
		if (clks == at + 1000) status[0] <= 1;
		if (clks == at + 2000) status[0] <= 0;
	end
	initial begin
		status = 0;
		if ($value$plusargs("status=%h", cfg)) status = cfg;
		{sd_ack, img_mounted, ioctl_download, ioctl_wr, ioctl_index} = 0;
		ioctl_addr = 0;
	end
	task load(input [8*32-1:0] name, input integer bytes);
		fd = $fopen(name, "rb");
		if (fd == 0) $fatal(1, "cannot open %0s", name);
		got = $fread(rom, fd);
		$fclose(fd);
		last = bytes;
		if (got != bytes) $display("%0s: read %0d bytes", name, got);
	endtask
	always @(posedge clk_sys) begin
		ioctl_wr <= 0;
		if (wait_n != 0) wait_n <= wait_n - 1;
		else case (stage)
			0, 3, 6: begin
				if (stage == 0) load("releases/boot1.rom", 32768);
				else if (stage == 3) load("releases/boot2.rom", 4352);
				else begin
					rom[0] = tb_top.chip.mem[0][15:8];
					rom[1] = tb_top.chip.mem[0][7:0];
					last = 2;
				end
				ioctl_index <= stage == 0 ? 16'h40 : stage == 3 ? 16'h80 : 16'h00;
				ioctl_download <= 1;
				ioctl_addr <= -27'd2;
				wait_n <= 8;
				stage <= stage + 1;
			end
			1, 4, 7:
				if (ioctl_addr + 27'd2 == last[26:0]) stage <= stage + 1;
				else if (!ioctl_wait && !ioctl_wr) begin
					ioctl_addr <= ioctl_addr + 27'd2;
					ioctl_dout <= {rom[ioctl_addr[14:0] + 15'd3], rom[ioctl_addr[14:0] + 15'd2]};
					ioctl_wr <= 1;
				end
			2, 5, 8: if (!ioctl_wait) begin
				ioctl_download <= 0;
				wait_n <= 100;
				stage <= stage + 1;
			end
			9: begin img_mounted[2] <= 1; stage <= 10; wait_n <= 20; end
			10: begin img_mounted <= 0; stage <= 11; end
			default: ;
		endcase
	end
endmodule
