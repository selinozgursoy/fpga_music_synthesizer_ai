`timescale 1ns / 1ps
// debounce: bouncing contacts give exactly one press pulse; short glitches none.
module tb_debounce;
    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1, btn = 0;
    wire level, press;
    debounce #(.CYCLES(100)) dut (.clk(clk), .reset(reset), .btn(btn), .level(level), .press(press));
    integer presses = 0, errors = 0, i;
    always @(posedge clk) if (press) presses = presses + 1;
    initial begin
        repeat (3) @(negedge clk); reset = 0;
        for (i = 0; i < 10; i = i + 1) begin btn = 1; #(130); btn = 0; #(170); end   // bounce
        btn = 1; #(3000);
        if (presses != 1 || !level) begin $display("ERROR: %0d presses, level %b", presses, level); errors = errors + 1; end
        for (i = 0; i < 10; i = i + 1) begin btn = 0; #(150); btn = 1; #(150); end   // release bounce
        btn = 0; #(3000);
        btn = 1; #(500); btn = 0; #(3000);                                      // 50-cycle glitch
        if (presses != 1 || level) begin $display("ERROR: glitch/release counted (%0d)", presses); errors = errors + 1; end
        btn = 1; #(3000);
        if (presses != 2) begin $display("ERROR: second press missed"); errors = errors + 1; end
        if (errors == 0) $display("PASS tb_debounce"); else $display("FAIL tb_debounce");
        $finish;
    end
endmodule
