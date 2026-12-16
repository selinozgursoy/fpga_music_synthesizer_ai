// audio_fx: mix the three voices and add an echo.
//
//   x = sat16((v0 + v1 + v2) * 3/8)
//   y = sat16(x + y[n - D] / 2)          (if echo is on; D = 150 or 300 ms)
//
// Delay line: 16K x 16 block RAM. Runs on strobes st4..st6 after each new
// audio sample, so `sample_out` is ready long before the next frame.

module audio_fx (
    input                    clk,
    input                    reset,
    input                    st4,
    input                    st5,
    input                    st6,
    input  signed [15:0]     v0, v1, v2,
    input                    echo_on,
    input                    echo_long,
    output reg signed [15:0] sample_out
);
    localparam [13:0] D_SHORT = 14'd7200, D_LONG = 14'd14400;

    function signed [15:0] sat16(input signed [18:0] v);
        sat16 = (v > 19'sd32767) ? 16'sh7FFF : (v < -19'sd32768) ? 16'sh8000 : v[15:0];
    endfunction

    wire signed [18:0] sum = {{3{v0[15]}}, v0} + {{3{v1[15]}}, v1} + {{3{v2[15]}}, v2};
    wire signed [18:0] mix = (sum >>> 2) + (sum >>> 3);

    reg [15:0] dline [0:16383];
    reg [13:0] wr_ptr;
    reg [15:0] d_q;
    reg signed [15:0] x;

    integer k;
    initial for (k = 0; k < 16384; k = k + 1) dline[k] = 16'd0;   // BRAM init

    wire [13:0] rd_ptr = wr_ptr - (echo_long ? D_LONG : D_SHORT);
    wire signed [15:0] d_s  = d_q;
    wire signed [18:0] y_wide = {{3{x[15]}}, x} + (echo_on ? {{4{d_s[15]}}, d_s[15:1]} : 19'sd0);

    always @(posedge clk)
        d_q <= dline[rd_ptr];

    always @(posedge clk) begin
        if (reset) begin
            wr_ptr     <= 14'd0;
            x          <= 16'sd0;
            sample_out <= 16'sd0;
        end else begin
            if (st4) x <= sat16(mix);
            if (st5) sample_out <= sat16(y_wide);
            if (st6) begin
                dline[wr_ptr] <= sample_out;
                wr_ptr        <= wr_ptr + 14'd1;
            end
        end
    end

endmodule
