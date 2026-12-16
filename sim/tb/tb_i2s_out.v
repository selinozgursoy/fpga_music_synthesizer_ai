`timescale 1ns / 1ps
// i2s_out driven by the codec clock model: one sample_tick per frame, and
// the codec decodes exactly the sample we provided (left = right).
module tb_i2s_out;
    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;
    wire bclk, lrclk, sdata, tickp;
    reg [15:0] sample = 0;
    i2s_out dut (.clk(clk), .reset(reset), .bclk(bclk), .lrclk(lrclk), .sample(sample),
                 .sdata(sdata), .sample_tick(tickp));
    codec_clock_model codec (.bclk(bclk), .lrclk(lrclk), .sdata(sdata));

    integer ticks = 0, errors = 0, f, checked = 0, tk;
    reg [15:0] sent [0:63];
    // produce a new sample at every tick, as the synth does
    always @(posedge clk) if (tickp) begin
        sent[ticks % 64] = sample;           // the value latched for this frame
        ticks = ticks + 1;
        sample <= 16'h8001 ^ (ticks * 16'h1357);
    end
    initial begin
        repeat (3) @(negedge clk); reset = 0;
        // after each frame, check the decoded words
        for (f = 0; f < 40; f = f + 1) begin
            @(negedge lrclk);                // frame end
            tk = ticks;                      // frames started so far
            #(400);                          // right word's LSB is sampled after LRCLK falls
            if (f >= 3) begin
                checked = checked + 1;
                if (codec.left !== codec.right || codec.left[31:16] !== sent[(tk - 1) % 64] ||
                    codec.left[15:0] !== 16'd0) begin
                    errors = errors + 1;
                    if (errors < 5) $display("ERROR frame %0d: L %h R %h sent %h", f, codec.left, codec.right, sent[(tk-1)%64]);
                end
            end
        end
        if (ticks < 39 || ticks > 41) begin $display("ERROR: %0d ticks for 40 frames", ticks); errors = errors + 1; end
        if (errors == 0) $display("PASS tb_i2s_out (%0d frames decoded)", checked);
        else             $display("FAIL tb_i2s_out");
        $finish;
    end
endmodule
