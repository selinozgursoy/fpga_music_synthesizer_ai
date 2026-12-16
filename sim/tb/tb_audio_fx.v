`timescale 1ns / 1ps
// audio_fx: mix gain 3/8, saturation, and the echo impulse response.
module tb_audio_fx;
    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;
    reg st4 = 0, st5 = 0, st6 = 0;
    reg signed [15:0] v0 = 0, v1 = 0, v2 = 0;
    reg echo_on = 1, echo_long = 0;
    wire signed [15:0] y;
    audio_fx dut (.clk(clk), .reset(reset), .st4(st4), .st5(st5), .st6(st6),
        .v0(v0), .v1(v1), .v2(v2), .echo_on(echo_on), .echo_long(echo_long), .sample_out(y));

    integer errors = 0, n;
    reg signed [15:0] out [0:30000];

    task step;   // one audio sample
        begin
            @(negedge clk) st4 = 1; @(negedge clk) begin st4 = 0; st5 = 1; end
            @(negedge clk) begin st5 = 0; st6 = 1; end @(negedge clk) st6 = 0;
        end
    endtask

    task expect(input integer i, input integer v);
        if (out[i] !== v) begin
            $display("ERROR sample %0d: %0d, expected %0d", i, out[i], v); errors = errors + 1;
        end
    endtask

    initial begin
        repeat (3) @(negedge clk); reset = 0;
        // impulse of 16000 on voice 0
        for (n = 0; n < 22000; n = n + 1) begin
            v0 = (n == 0) ? 16'sd16000 : 16'sd0;
            step;
            out[n] = y;
        end
        expect(0, 6000);             // 16000 * 3/8
        expect(1, 0);
        expect(7200, 3000);          // first echo, half as loud, 150 ms later
        expect(7199, 0);
        expect(14400, 1500);         // second echo
        expect(21600, 750);
        // saturation: three full-scale voices
        v0 = 32767; v1 = 32767; v2 = 32767; echo_on = 0;
        step; step;
        if (y !== 16'sh7FFF) begin $display("ERROR: no positive saturation (%0d)", y); errors = errors + 1; end
        v0 = -32768; v1 = -32768; v2 = -32768;
        step; step;
        if (y !== -16'sd32768) begin $display("ERROR: no negative saturation (%0d)", y); errors = errors + 1; end
        if (errors == 0) $display("PASS tb_audio_fx");
        else             $display("FAIL tb_audio_fx (%0d errors)", errors);
        $finish;
    end
endmodule
