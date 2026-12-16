// video_timing: 640 x 480 at 60 Hz (25 MHz pixel clock; the standard is
// 25.175 MHz, 25.0 gives 59.5 Hz, which monitors accept). Syncs active low.

module video_timing (
    input            clk,
    input            reset,
    output reg [9:0] x,
    output reg [9:0] y,
    output reg       de,
    output reg       hs,
    output reg       vs,
    output reg       frame              // 1-cycle pulse at the start of a frame
);
    localparam H_ACT = 640, H_FP = 16, H_SYNC = 96, H_BP = 48, H_TOT = 800;
    localparam V_ACT = 480, V_FP = 10, V_SYNC = 2,  V_BP = 33, V_TOT = 525;

    reg [9:0] h, v;
    always @(posedge clk) begin
        if (reset) begin
            h <= 10'd0; v <= 10'd0;
            x <= 10'd0; y <= 10'd0; de <= 1'b0; hs <= 1'b1; vs <= 1'b1; frame <= 1'b0;
        end else begin
            h <= (h == H_TOT - 1) ? 10'd0 : h + 10'd1;
            if (h == H_TOT - 1)
                v <= (v == V_TOT - 1) ? 10'd0 : v + 10'd1;
            x     <= h;
            y     <= v;
            de    <= (h < H_ACT) && (v < V_ACT);
            hs    <= !((h >= H_ACT + H_FP) && (h < H_ACT + H_FP + H_SYNC));
            vs    <= !((v >= V_ACT + V_FP) && (v < V_ACT + V_FP + V_SYNC));
            frame <= (h == 10'd0) && (v == 10'd0);
        end
    end
endmodule
