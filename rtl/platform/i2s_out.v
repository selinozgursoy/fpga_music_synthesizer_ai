// i2s_out: sends 16-bit samples to the codec, which is the I2S master.
//
// BCLK and LRCLK come from the codec and are oversampled with the 100 MHz
// system clock (BCLK = 3.07 MHz, so ~32 system clocks per bit). LRCLK is read
// on BCLK rising edges; when it changes a new channel starts and the word is
// loaded; the MSB goes out on the next falling edge, one BCLK after the
// LRCLK change, as I2S requires. Both channels get the same (mono) sample.
// `sample_tick` pulses at the start of each frame: compute the next sample.

module i2s_out (
    input               clk,
    input               reset,
    input               bclk,              // asynchronous, from the codec
    input               lrclk,
    input        [15:0] sample,
    output reg          sdata,
    output reg          sample_tick
);
    (* ASYNC_REG = "TRUE" *) reg [2:0] b_s, l_s;
    reg [15:0] frame_sample;
    reg [31:0] shreg;
    reg        lr_prev;

    wire b_rise = (b_s[2:1] == 2'b01);
    wire b_fall = (b_s[2:1] == 2'b10);
    wire lr     = l_s[2];

    always @(posedge clk) begin
        b_s <= {b_s[1:0], bclk};
        l_s <= {l_s[1:0], lrclk};
        sample_tick <= 1'b0;
        if (reset) begin
            sdata   <= 1'b0;
            shreg   <= 32'd0;
            lr_prev <= 1'b0;
            frame_sample <= 16'd0;
        end else begin
            if (b_rise && lr != lr_prev) begin
                lr_prev <= lr;
                if (!lr) begin                     // left channel: new frame
                    frame_sample <= sample;
                    shreg        <= {sample, 16'd0};
                    sample_tick  <= 1'b1;
                end else begin
                    shreg        <= {frame_sample, 16'd0};
                end
            end else if (b_fall) begin
                sdata <= shreg[31];
                shreg <= {shreg[30:0], 1'b0};
            end
        end
    end

endmodule
