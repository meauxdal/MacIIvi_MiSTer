module tb_iivi_jmfb;
    // Coincident rising edges at 32.5/65 MHz, independent 100 MHz pixels.
    bit clk, mem, vid;
    always #20 mem = !mem;
    initial begin
        #20;
        forever #40 clk = !clk;
    end
    always #13 vid = !vid;

    bit reset = 1, hard_reset = 1, monitor, sel, rw, rom_wr;
    bit [23:0] addr;
    bit [15:0] din, rom_data;
    bit [14:0] rom_addr;
    bit [1:0] ds;
    wire [15:0] dout, ack_count;
    wire ack_n, irq_n, ce, de, rom_wait;
    wire [23:0] rgb;
    wire [28:0] da;
    wire [7:0] count, be;
    wire [63:0] wd;
    wire rd, we;
    bit valid;
    bit [63:0] q;
    integer ticks = 0, left = 0, latency, ptr, j;
    wire busy = ticks % 11 < 3;
    reg [7:0] vram [0:1048575];
    iivi_jmfb dut (
        .clk_sys(clk), .clk_mem(mem), .clk_vid_100(vid), .reset, .hard_reset,
        .monitor_512(monitor), .rom_wr, .rom_addr, .rom_data, .rom_wait,
        .select(sel), .rw, .addr, .ds, .din, .dout, .ack_n, .irq_n, .ack_count,
        .ce_pixel(ce), .vga_r(rgb[23:16]), .vga_g(rgb[15:8]), .vga_b(rgb[7:0]), .vga_de(de),
        .DDRAM_BUSY(busy), .DDRAM_DOUT_READY(valid), .DDRAM_DOUT(q),
        .DDRAM_ADDR(da), .DDRAM_BURSTCNT(count), .DDRAM_BE(be),
        .DDRAM_RD(rd), .DDRAM_WE(we), .DDRAM_DIN(wd)
    );

    always @(posedge mem) begin
        ticks <= ticks + 1;
        if (ticks > 40000000) $fatal(1, "frame timeout");
        valid <= 0;
        if ((rd || we) && !busy) begin
            if (left || da < 'h4800000 || da + count > 'h4820000 ||
                !count || count > 8 || (we && count != 1)) $fatal(1, "DDR command");
            ptr = da[16:0] * 8;
            if (we) begin
                for (j=0; j<8; j=j+1) if (be[7-j]) vram[ptr+j] = wd[56-8*j +: 8];
            end else begin
                left = count;
                latency = 5 + ticks % 8;
            end
        end else if (left) begin
            if (latency) latency = latency - 1;
            else if (ticks % 7) begin
                valid <= 1;
                for (j=0; j<8; j=j+1) q[56-8*j +: 8] <= vram[ptr+j];
                left = left - 1;
                ptr = ptr + 8;
            end
        end
    end

    task automatic access(input bit reading, input [23:0] address,
                          input [15:0] value, input [1:0] lanes = 3);
        integer start;
        reg [15:0] prev;
        begin
            @(negedge clk);
            start = ticks;
            prev = ack_count;
            addr = address;
            din = value;
            ds = lanes;
            rw = reading;
            sel = 1;
            @(negedge clk);
            while (ack_n) begin
                @(negedge clk);
                if (ticks - start > 800) $fatal(1, "timeout %h", addr);
            end
            repeat (2) @(negedge clk);
            if (ack_n || ack_count != prev + 16'd1) $fatal(1, "DTACK %h",addr);
            if (rw && dout !== value) $fatal(1, "read %h got %h expected %h",addr,dout,value);
            sel = 0;
            @(negedge clk);
            if (!ack_n) $fatal(1, "held DTACK");
        end
    endtask

    localparam R = 24'h200000;
    task automatic reg16(input [9:0] offset, input [15:0] value);
        access(0, R+offset, 0);
        access(0, R+offset+2, value);
    endtask

    reg [7:0] rom [0:32767];
    integer fd, i, mon, mode, width, height, stride, base, x, y, pos, idx, total = 0;
    reg [23:0] expected;
    bit checking;
    initial begin
        fd = $fopen("releases/boot1.rom", "rb");
        if (!fd || $fread(rom,fd) != 32768) $fatal(1, "boot1.rom");
        $fclose(fd);
        for (i=0; i<1048576; i=i+1) vram[i] = (i*73) ^ (i>>5);
        repeat (8) @(negedge clk);
        hard_reset = 0;
        for (i=0; i<32768; i=i+2) begin
            rom_addr = i;
            rom_data = {rom[i+1],rom[i]};
            rom_wr = 1;
            @(negedge clk);
            rom_wr = 0;
            @(negedge clk);
            if (rom_wait) $fatal(1,"ROM loader stuck");
        end
        reset = 0;
        repeat (5) @(negedge clk);
        access(1, 'hfffffc, 'hffff);
        access(1, 'hffffff, 'hff78, 1);
        for (i=0; i<16384; i=i+1) access(1,'hff0002+4*i,{8'hff,rom[16384+i]});
        access(0, 'hf4b00, 'haaaa);
        access(0, 'hf4b02, 'h5555);
        access(0, 'hf4b01, 'h00cc, 1);
        access(1, 'hf4b00, 'haacc);
        access(1, 'hf4b02, 'h5555);
        access(1, 'h100000, 0);
        reg16(0, 4);
        for (i=0; i<8; i=i+1) begin
            access(0, 4*i, 'haa10+i);
            access(0, 4*i+2, 'h2030+'h101*i);
            access(1, 4*i, 'h10+i);
            access(1, 4*i+2, 'h2030+'h101*i);
        end
        access(0, 0, 'hff00, 2);
        access(0, 1, 'h0099, 1);
        access(0, 3, 'h0088, 1);
        access(1, 0, 'h0099);
        access(1, 2, 'h2088);
        // The first displayed RGB pixel is at byte 192 (block 16).
        access(0, 256, 'hab12);
        access(0, 258, 'h3456);
        access(1, 256, 'h0012);
        access(1, 258, 'h3456);
        if ({vram[192],vram[196],vram[200]} !== 24'h123456) $fatal(1, "RGB layout");
        reg16(0, 0);
        access(1, 0, 'h9911);
        access(1, 4, 'h2021);
        access(1, 8, 'h8831);
        access(1, 12, 'h1415);
        $display("PASS ROM lanes, sizing, split cycles, planar layout, masked readback");

        // Different channel tables exercise DirectColor as well as indexed video.
        reg16('h200,0);
        for (i=0; i<256; i=i+1) begin
            reg16('h204,i^'h12);
            reg16('h204,i^'h45);
            reg16('h204,i^'h78);
        end
        reg16('h200,0);
        access(1,R+'h204,0);
        access(1,R+'h206,'h12);
        access(1,R+'h206,'h45);
        access(1,R+'h206,'h78);

        for (mon=0; mon<2; mon=mon+1) for (mode=0; mode<5; mode=mode+1) begin
            monitor = mon;
            width = mon ? 512 : 640;
            height = mon ? 384 : 480;
            stride = mode == 4 ? width*3+8 : (width >> (3-mode))+4;
            base = mode == 4 ? 192 : 32;
            reg16(0,'h8000);
            access(1,R+2,mon ? 'h8400 : 'h8c00);
            reg16('h13c,0);
            reg16(8,mode == 4 ? 3 : 1);
            reg16(12,stride / (mode == 4 ? 8 : 4));
            reg16('h208,mode == 4 ? 'h1b : 1+mode*8);
            reg16('h300,mon ? 47 : 63);
            reg16('h304,mon ? 240 : 167);
            reg16('h10c,width-2);
            reg16('h110,mon ? 30 : 62);
            reg16('h114,mon ? 30 : 62);
            reg16('h118,mon ? 62 : 94);
            reg16('h124,height*2);
            reg16('h128,mon ? 38 : 78);
            reg16('h12c,6);
            reg16('h130,mon ? 2 : 6);
            reg16(0,mode == 4 ? 'h8044 : 'h8040);
            reg16('h13c,1);
            wait (!irq_n);
            access(0,R+'h148,0,2);
            wait (irq_n);
            wait (!de);
            checking = 1;
            fork
                begin
                    while (checking) begin
                        access(0, mode == 4 ? 'h140002 : 'hf4b02, 'ha55a);
                        access(1, mode == 4 ? 'h140002 : 'hf4b02, 'ha55a);
                    end
                end
                begin
                    for (y=0; y<height; y=y+1) begin
                        for (x=0; x<width; x=x+1) begin
                            @(negedge vid);
                            while (!(de && ce)) @(negedge vid);
                            pos = base + y*stride;
                            if (mode == 4) begin
                                pos = pos + 12*(x/4) + (x%4);
                                expected = {vram[pos],vram[pos+4],vram[pos+8]};
                            end else begin
                                idx = (vram[pos+((x<<mode)>>3)] >> (8-(1<<mode)-((x<<mode)&7))) &
                                      ((1<<(1<<mode))-1);
                                expected = {3{idx[7:0]}};
                            end
                            expected = expected ^ 24'h124578;
                            if (rgb !== expected)
                                $fatal(1, "mode %d (%d,%d) got %h want %h",mode,x,y,rgb,expected);
                            total = total + 1;
                        end
                    end
                    checking = 0;
                end
            join
            $display("PASS width %d mode %d",width,mode);
        end
        // Reset while the arbiter is still draining a scanline burst.
        wait (left > 3);
        @(negedge clk);
        reset = 1;
        repeat (4) @(negedge clk);
        reset = 0;
        access(1, 'hfffffe, 'hff78);
        access(1, 0, 'h9911);
        access(1, 4, 'h2021);
        if (!irq_n) $fatal(1, "VBL after reset");
        $display("PASS warm reset and %d pixels",total);
        $finish;
    end
endmodule
