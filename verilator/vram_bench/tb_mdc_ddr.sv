module tb_mdc_ddr;
    reg clk = 0, reset = 1, small_monitor = 0, as_n = 1, rw;
    always #1 clk = !clk;
    reg [31:0] addr;
    reg [15:0] data;
    reg [1:0] ds;
    wire [15:0] result, misses;
    wire [23:0] rgb;
    wire ack, de, ce, rd, we;
    wire [28:0] da;
    wire [7:0] count, be;
    wire [63:0] wd;
    reg [63:0] q;
    reg valid = 0;
    integer ticks = 0, remaining = 0, delay_cycles, a, j, writes = 0;
    wire busy = ticks % 11 < 3;
    reg [7:0] mem [0:1048575];
    nubus_video_mdc824 #(.DDR_VRAM(1)) card (
        .clk(clk), .reset(reset), .addr(addr), .data_in(data), .data_out(result),
        .uds_lds(ds), .cpu_longword(1'b0), .rw_n(rw), .cpu_as_n(as_n), .select(!as_n),
        .ack_n(ack), .vga_r(rgb[23:16]), .vga_g(rgb[15:8]), .vga_b(rgb[7:0]),
        .vga_blank(de), .ce_pixel(ce), .monitor_512(small_monitor), .rom_wr(1'b0),
        .overlay_en(1'b0), .monochrome(1'b0), .scan_misses(misses),
        .ddr_busy(busy), .ddr_valid(valid), .ddr_data(q), .ddr_rd(rd), .ddr_we(we),
        .ddr_addr(da), .ddr_count(count), .ddr_be(be), .ddr_write(wd)
    );

    always @(posedge clk) begin
        ticks <= ticks + 1;
        if (ticks > 18000000) $fatal(1, "timeout");
        valid <= 0;
        if ((rd || we) && !busy) begin
            if (remaining || da < 'h6000000 || da + count > 'h6020000 ||
                !count || count > 32 || (we && count != 1)) $fatal(1, "bad command");
            a = da[16:0] * 8;
            if (we) begin
                writes = writes + 1;
                for (j=0; j<8; j=j+1) if (be[j]) mem[a+j] = wd[8*j +: 8];
            end else begin
                remaining = count;
                delay_cycles = 5 + ticks % 8;
            end
        end else if (remaining) begin
            if (delay_cycles) delay_cycles = delay_cycles - 1;
            else if (ticks % 7) begin
                valid <= 1;
                for (j=0; j<8; j=j+1) q[8*j +: 8] <= mem[a+j];
                remaining = remaining - 1;
                a = a + 8;
            end
        end
    end

    task automatic access(input bit reading, input [31:0] address,
                          input [15:0] value, input [1:0] lanes);
        integer start;
        begin
            @(negedge clk);
            start = ticks;
            addr = address;
            data = value;
            ds = lanes;
            rw = reading;
            as_n = 0;
            @(negedge clk);
            while (ack) begin
                @(negedge clk);
                if (ticks - start > 400) $fatal(1, "CPU timeout");
            end
            if (reading && result !== value)
                $fatal(1, "read %h got %h expected %h", address, result, value);
            as_n = 1;
            @(negedge clk);
        end
    endtask

    localparam REG = 32'hfe200000, VR = 32'hfe000000;
    integer i, mon, mode, width, height, stride, base, x, y, pos, idx, total = 0;
    reg [23:0] expected;
    reg checking = 0;
    initial begin
        for (i=0; i<1048576; i=i+1) mem[i] = (i*73) ^ (i>>5);
        repeat (5) @(negedge clk);
        reset = 0;
        access(0, VR, 'habcd, 3);
        access(0, VR+2, 'h0123, 3);
        access(0, VR, 'h5500, 2);
        access(1, VR, 'h55cd, 3);
        access(1, VR+2, 'h0123, 3);
        if (writes >= 3) $fatal(1, "stores did not merge");
        access(0, REG+2, 6, 3);
        access(0, VR+8, 'h11aa, 3);
        access(0, VR+10, 'hbbcc, 3);
        access(1, VR+8, 'h00aa, 3);
        access(1, VR+10, 'hbbcc, 3);
        access(0, VR+'h155554, 'h0042, 3);
        access(1, VR+'h155554, 'h0042, 3);
        access(1, VR+'h155556, 'hffff, 3);
        access(0, REG+2, 2, 3);
        access(1, VR+6, 'haabb, 3);
        access(1, VR+8, {8'hcc,mem[9]}, 3);
        wait (remaining > 2);
        @(negedge clk);
        reset = 1;
        repeat (3) @(negedge clk);
        reset = 0;
        access(1, VR, 'h55cd, 3);
        $display("PASS masked, combined, packed and boundary accesses, reset during burst");
        for (mon=0; mon<2; mon=mon+1) for (mode=0; mode<5; mode=mode+1) begin
            small_monitor = mon;
            width = mon ? 512 : 640;
            height = mon ? 384 : 480;
            stride = mode == 4 ? width*3+8 : (width >> (3-mode))+4;
            base = mode == 4 ? 192 : 32;
            if (mode == 4) begin
                access(0, REG+2, 6, 3);
                access(0, VR+256, 'h0012, 3);
                access(0, VR+258, 'h3456, 3);
                access(1, VR+258, 'h3456, 3);
                if ({mem[192],mem[193],mem[194]} !== 24'h123456) $fatal(1, "RGB layout");
                access(0, REG+2, 2, 3);
            end
            access(0, REG+10, mode == 4 ? 3 : 1, 3);
            access(0, REG+14, stride / (mode == 4 ? 8 : 4), 3);
            access(0, REG+'h20a, mode == 4 ? 'h1a : mode*8, 1);
            wait (card.v_cnt == card.v_total-1 && card.h_cnt == 0);
            checking = 1;
            fork
                begin
                    while (checking) begin
                        access(0, VR+'hf4b00, 'ha55a, 3);
                        access(1, VR+'hf4b00, 'ha55a, 3);
                    end
                end
                begin
                    for (y=0; y<height; y=y+1) begin
                        for (x=0; x<width; x=x+1) begin
                            @(negedge clk);
                            while (!(de && ce)) @(negedge clk);
                            pos = base + y*stride;
                            if (mode == 4) begin
                                pos = pos + 3*x;
                                expected = {mem[pos],mem[pos+1],mem[pos+2]};
                            end else begin
                                idx = (mem[pos+((x<<mode)>>3)] >> (8-(1<<mode)-((x<<mode)&7))) &
                                      ((1<<(1<<mode))-1);
                                expected = idx==0 ? 'heeeeee : idx==1 ? 'h222222 : {3{idx[7:0]}};
                            end
                            if (rgb !== expected)
                                $fatal(1, "mode %d (%d,%d) got %h want %h",mode,x,y,rgb,expected);
                            total = total + 1;
                        end
                    end
                    checking = 0;
                end
            join
            if (misses) $fatal(1, "late lines %d",misses);
            $display("PASS width %d mode %d",width,mode);
        end
        // Only 21 complete triples fit in the last 64 bytes.
        access(0, REG+10, 'h3fff, 3);
        wait (card.v_cnt == card.v_total-1 && card.h_cnt == 0);
        for (x=0; x<512; x=x+1) begin
            @(negedge clk);
            while (!(de && ce)) @(negedge clk);
            pos = 'hfffc0 + 3*x;
            expected = x < 21 ? {mem[pos],mem[pos+1],mem[pos+2]} : 0;
            if (rgb !== expected) $fatal(1, "clip at %d",x);
        end
        $display("PASS VRAM clipping and %d full-frame pixels",total);
        $finish;
    end
endmodule
