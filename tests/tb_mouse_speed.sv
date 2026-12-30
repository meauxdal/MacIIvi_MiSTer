// iverilog -g2012 -s tb_mouse_speed -o /tmp/mouse tests/tb_mouse_speed.sv rtl/adb_device.sv && vvp /tmp/mouse
module tb_mouse_speed;
    reg clk = 0;
    always #5 clk = ~clk;
    reg [1:0] speed = 0;
    reg [24:0] packet = 0;
    wire [24:0] scaled;
    se30_mouse_speed dut (.clk(clk), .speed(speed), .ps2_in(packet), .ps2_out(scaled));

    integer rx = 0, ry = 0;
    task send(input integer x, y, input bit button);
        integer dx, dy;
        reg [24:0] expected;
        begin
            @(negedge clk);
            packet = {~packet[24], y[7:0], x[7:0], 2'b00, y[8], x[8], 3'b000, button};
            rx = rx + x;
            ry = ry + y;
            dx = rx >>> speed;
            dy = ry >>> speed;
            rx = rx - (dx <<< speed);
            ry = ry - (dy <<< speed);
            expected = {packet[24], dy[7:0], dx[7:0], 2'b00, dy[8], dx[8], 3'b000, button};
            repeat (3) begin
                @(negedge clk);
                if (scaled !== expected)
                    $fatal(1, "speed %d packet %h got %h expected %h", speed, packet, scaled, expected);
            end
        end
    endtask

    integer i;
    initial begin
        for (i = 0; i < 4; i = i + 1) begin
            speed = i[1:0];
            repeat (8) send(1, -1, 0);
            send(0, 0, 1);
            send(-256, 255, 1);
            send(248, -255, 0);
        end
        $display("PASS mouse speed");
        $finish;
    end
endmodule
