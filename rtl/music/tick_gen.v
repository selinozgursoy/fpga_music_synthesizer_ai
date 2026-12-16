// tick_gen: one tick per 16th note. Counts audio sample strobes up to the
// song's samples-per-tick. Holds while disabled (paused or stopped).

module tick_gen (
    input         clk,
    input         reset,
    input         enable,
    input         sample_tick,           // one pulse per audio frame (48 kHz)
    input  [15:0] samples_per_tick,
    output reg    tick
);
    reg [15:0] count;

    always @(posedge clk) begin
        tick <= 1'b0;
        if (reset) begin
            count <= 16'd0;
        end else if (enable && sample_tick) begin
            if (count + 16'd1 >= samples_per_tick) begin
                count <= 16'd0;
                tick  <= 1'b1;
            end else begin
                count <= count + 16'd1;
            end
        end
    end

endmodule
