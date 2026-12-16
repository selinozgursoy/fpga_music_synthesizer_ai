// scope_buffer: captures 640 audio samples for the waveform display.
// Write side (system clock): wait for a rising zero crossing, capture into
// the back bank, then swap banks and hold for HOLD samples (steady picture).
// Read side (pixel clock): 1-cycle read of the front bank.

module scope_buffer #(
    parameter HOLD = 1600                   // ~33 ms at 48 kHz
) (
    input                   wclk,
    input                   reset,
    input                   we,             // one pulse per audio sample
    input  signed [15:0]    sample,
    input                   rclk,
    input            [9:0]  raddr,          // 0..639
    output reg signed [7:0] rdata
);
    reg [7:0] ram [0:2047];                 // {bank, addr}
    integer k;
    initial for (k = 0; k < 2048; k = k + 1) ram[k] = 8'd0;

    localparam ARM = 2'd0, CAP = 2'd1, HOLDS = 2'd2;
    reg [1:0]  state;
    reg [9:0]  waddr;
    reg [10:0] hold;
    reg        front;                       // bank being displayed
    reg signed [15:0] prev;

    always @(posedge wclk) begin
        if (reset) begin
            state <= ARM; waddr <= 10'd0; hold <= 11'd0; front <= 1'b0; prev <= 16'sd0;
        end else if (we) begin
            prev <= sample;
            case (state)
                ARM: if (prev < 0 && sample >= 0) begin
                    waddr <= 10'd0;
                    state <= CAP;
                end
                CAP: begin
                    ram[{~front, waddr}] <= sample[15:8];
                    if (waddr == 10'd639) begin
                        front <= ~front;
                        hold  <= 11'd0;
                        state <= HOLDS;
                    end
                    waddr <= waddr + 10'd1;
                end
                HOLDS: if (hold == HOLD - 1) state <= ARM;
                       else hold <= hold + 11'd1;
                default: state <= ARM;
            endcase
        end
    end

    (* ASYNC_REG = "TRUE" *) reg f0, f1;
    always @(posedge rclk) begin
        f0    <= front;
        f1    <= f0;
        rdata <= ram[{f1, raddr}];
    end
endmodule
