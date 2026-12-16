`timescale 1ns / 1ps
// tmds_encoder: every video word decodes back to its byte (DVI decoding
// rule), running DC disparity stays bounded, control tokens are correct.
module tb_tmds_encoder;
    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1, de = 0, c0 = 0, c1 = 0;
    reg [7:0] d = 0;
    wire [9:0] q;
    tmds_encoder dut (.clk(clk), .reset(reset), .de(de), .d(d), .c0(c0), .c1(c1), .q(q));

    function [7:0] decode(input [9:0] w);
        reg [7:0] b;
        integer k;
        begin
            b = w[9] ? ~w[7:0] : w[7:0];
            decode[0] = b[0];
            for (k = 1; k < 8; k = k + 1)
                decode[k] = w[8] ? (b[k] ^ b[k-1]) : ~(b[k] ^ b[k-1]);
        end
    endfunction

    integer i, errors = 0, disp = 0, maxdisp = 0, k, ones;
    reg [7:0] sent;
    reg was_de;
    reg [1:0] ctl;
    initial begin
        repeat (3) @(negedge clk); reset = 0;
        for (i = 0; i < 20000; i = i + 1) begin
            @(negedge clk);
            // check the word produced from last cycle's inputs
            if (i > 0) begin
                if (was_de) begin
                    if (decode(q) !== sent) begin
                        errors = errors + 1;
                        if (errors < 5) $display("ERROR: %h -> %b decodes to %h", sent, q, decode(q));
                    end
                    ones = 0;
                    for (k = 0; k < 10; k = k + 1) ones = ones + q[k];
                    disp = disp + 2 * ones - 10;
                    if (disp > maxdisp) maxdisp = disp;
                    if (-disp > maxdisp) maxdisp = -disp;
                end else begin
                    disp = 0;
                    if (q !== ((ctl == 0) ? 10'b1101010100 : (ctl == 1) ? 10'b0010101011 :
                               (ctl == 2) ? 10'b0101010100 : 10'b1010101011)) begin
                        errors = errors + 1; $display("ERROR: control token %0d -> %b", ctl, q);
                    end
                end
            end
            // new inputs: long video runs (biased data too), short blanking
            de = (i % 1000) < 900;
            d  = (i % 3000 < 1500) ? $random : 8'hFF ^ (i[0] ? 8'h01 : 8'h00);
            {c1, c0} = i[1:0];
            was_de = de; sent = d; ctl = {c1, c0};
        end
        if (maxdisp > 20) begin $display("ERROR: DC disparity reached %0d", maxdisp); errors = errors + 1; end
        if (errors == 0) $display("PASS tb_tmds_encoder (max running disparity %0d)", maxdisp);
        else             $display("FAIL tb_tmds_encoder (%0d errors)", errors);
        $finish;
    end
endmodule
