// sync_bus: two-flop synchronizer for a slowly changing status bus going to
// another clock domain (display only: a value may be one frame late).

module sync_bus #(
    parameter W = 8
) (
    input              clk,              // destination clock
    input      [W-1:0] d,
    output reg [W-1:0] q
);
    (* ASYNC_REG = "TRUE" *) reg [W-1:0] s0;
    always @(posedge clk) begin
        s0 <= d;
        q  <= s0;
    end
endmodule
