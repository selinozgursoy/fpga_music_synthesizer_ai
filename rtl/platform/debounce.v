// debounce: synchronize a push button, wait until it has been stable for
// CYCLES clocks, and pulse `press` for one clock on each new press.

module debounce #(
    parameter CYCLES = 1000000            // 10 ms at 100 MHz
) (
    input      clk,
    input      reset,
    input      btn,                       // raw, asynchronous
    output reg level,                     // debounced level
    output reg press                      // 1-cycle pulse on press
);
    reg s0, s1;
    reg [$clog2(CYCLES+1)-1:0] count;

    always @(posedge clk) begin
        s0    <= btn;
        s1    <= s0;
        press <= 1'b0;
        if (reset) begin
            level <= 1'b0;
            count <= 0;
        end else if (s1 == level) begin
            count <= 0;
        end else if (count == CYCLES - 1) begin
            count <= 0;
            level <= s1;
            press <= s1;
        end else begin
            count <= count + 1'b1;
        end
    end

endmodule
