`timescale 1ns / 1ps
// Behavioral ADAU1761 serial port as I2S master: makes BCLK (64 per frame)
// and LRCLK, and decodes the FPGA's SDATA (sampled on BCLK rising edges,
// MSB one BCLK after each LRCLK edge). Exposes the last left/right words.
// (right is complete one rising edge after LRCLK falls)
module codec_clock_model #(
    parameter real BCLK_HALF_NS = 162.76   // 3.072 MHz
) (
    output reg bclk,
    output reg lrclk,
    input      sdata
);
    reg [31:0] sh, left, right;
    integer bitn, frames;
    initial begin
        bclk = 0; lrclk = 0; bitn = 0; frames = 0; sh = 0; left = 0; right = 0;
        forever begin
            #(BCLK_HALF_NS) bclk = 1;
            // rising edge: sample. The word for a channel is the 32 bits on the
            // rising edges 1..32 after its LRCLK edge, so bit 32 (the LSB) is
            // sampled just after LRCLK has already switched to the other channel.
            sh = {sh[30:0], sdata};
            if (bitn == 32) left = sh;
            if (bitn == 0 && frames > 0) right = sh;
            #(BCLK_HALF_NS) bclk = 0;
            bitn = bitn + 1;
            if (bitn == 32) lrclk = 1;          // falling edge: switch channel
            else if (bitn == 64) begin lrclk = 0; bitn = 0; frames = frames + 1; end
        end
    end
endmodule
