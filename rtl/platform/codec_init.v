// codec_init: configures the ADAU1761 over I2C after power-up.
//
// The codec is clocked directly from MCLK = 12.288 MHz (256 x 48 kHz, no
// PLL) and is the I2S master: it drives BCLK (64 x fs) and LRCLK, and the
// FPGA sends playback data on its serial input. Register meanings are from
// the ADAU1761 datasheet. 7-bit address 0x3B (ADDR1 = ADDR0 = 1).

module codec_init #(
    parameter POWERUP_CYCLES = 2000000,   // 20 ms before the first write
    parameter CLOCK_CYCLES   = 500000,    // 5 ms after enabling the core clock
    parameter QUARTER        = 250        // I2C: 100 kHz at 100 MHz
) (
    input      clk,
    input      reset,
    output reg done,
    output reg error,                     // some write was not acknowledged
    output     scl_o,
    output     sda_o,
    input      sda_i
);
    localparam N = 13;
    localparam [7:0] DEV_W = 8'h76;       // 0x3B << 1, write

    function [23:0] reg_write(input [3:0] i);   // {register, value}
        case (i)
            4'd0:  reg_write = {16'h4000, 8'h01}; // R0  clock control: core on, MCLK pin, 256 x fs
            4'd1:  reg_write = {16'h4015, 8'h01}; // R15 serial port 0: codec is I2S master
            4'd2:  reg_write = {16'h401C, 8'h21}; // R22 playback mixer L: left DAC in, enabled
            4'd3:  reg_write = {16'h401E, 8'h41}; // R24 playback mixer R: right DAC in, enabled
            4'd4:  reg_write = {16'h4023, 8'hE7}; // R29 headphone L: 0 dB, unmuted, enabled
            4'd5:  reg_write = {16'h4024, 8'hE7}; // R30 headphone R
            4'd6:  reg_write = {16'h4025, 8'hE7}; // R31 line out L: 0 dB, unmuted
            4'd7:  reg_write = {16'h4026, 8'hE7}; // R32 line out R
            4'd8:  reg_write = {16'h4029, 8'h03}; // R35 playback power: L and R on
            4'd9:  reg_write = {16'h402A, 8'h03}; // R36 DAC control 0: both DACs on
            4'd10: reg_write = {16'h40F2, 8'h01}; // R58 serial input route: to the DACs
            4'd11: reg_write = {16'h40F9, 8'h7F}; // R65 clock enable 0: all engines
            default: reg_write = {16'h40FA, 8'h03}; // R66 clock enable 1: both clock generators
        endcase
    endfunction

    localparam S_WAIT = 2'd0, S_SEND = 2'd1, S_BUSY = 2'd2, S_DONE = 2'd3;
    reg [1:0]  state;
    reg [3:0]  idx;
    reg [22:0] timer;
    reg        go;
    wire       busy, nack;
    wire [23:0] rw = reg_write(idx);

    i2c_master #(.QUARTER(QUARTER)) i2c (
        .clk(clk), .reset(reset), .start(go), .bytes({DEV_W, rw}),
        .busy(busy), .nack(nack), .scl_o(scl_o), .sda_o(sda_o), .sda_i(sda_i)
    );

    always @(posedge clk) begin
        go <= 1'b0;
        if (reset) begin
            state <= S_WAIT;
            idx   <= 4'd0;
            timer <= POWERUP_CYCLES;
            done  <= 1'b0;
            error <= 1'b0;
        end else begin
            case (state)
                S_WAIT: if (timer == 0) state <= S_SEND;
                        else timer <= timer - 1'b1;
                S_SEND: begin
                    go    <= 1'b1;
                    state <= S_BUSY;
                end
                S_BUSY: if (!go && !busy) begin
                    if (nack) error <= 1'b1;
                    if (idx == N - 1) begin
                        state <= S_DONE;
                    end else begin
                        idx   <= idx + 4'd1;
                        timer <= (idx == 4'd0) ? CLOCK_CYCLES : 23'd0;
                        state <= S_WAIT;
                    end
                end
                S_DONE: done <= 1'b1;
            endcase
        end
    end

endmodule
