// tmds_encoder: DVI 1.0 TMDS 8b/10b encoding for one channel.
// Video period: transition-minimizing XOR/XNOR stage, then DC balancing with
// a running disparity count. Blanking: the four control tokens for {c1, c0}.

module tmds_encoder (
    input            clk,
    input            reset,
    input            de,
    input      [7:0] d,
    input            c0,
    input            c1,
    output reg [9:0] q
);
    function [3:0] ones8(input [7:0] v);
        integer k;
        begin
            ones8 = 4'd0;
            for (k = 0; k < 8; k = k + 1) ones8 = ones8 + v[k];
        end
    endfunction

    // stage 1: minimize transitions
    wire [3:0] n1d  = ones8(d);
    wire       use_xnor = (n1d > 4'd4) || (n1d == 4'd4 && d[0] == 1'b0);
    wire [8:0] qm;
    assign qm[0] = d[0];
    genvar i;
    generate
        for (i = 1; i < 8; i = i + 1) begin : g
            assign qm[i] = use_xnor ? ~(qm[i-1] ^ d[i]) : (qm[i-1] ^ d[i]);
        end
    endgenerate
    assign qm[8] = ~use_xnor;

    // stage 2: DC balance
    wire [3:0]        n1q  = ones8(qm[7:0]);
    wire signed [4:0] diff = $signed({1'b0, n1q}) - $signed(5'd4);   // (ones - zeros) / 2
    reg  signed [4:0] cnt;                                           // disparity / 2

    always @(posedge clk) begin
        if (reset) begin
            cnt <= 5'sd0;
            q   <= 10'd0;
        end else if (!de) begin
            cnt <= 5'sd0;
            case ({c1, c0})
                2'b00: q <= 10'b1101010100;
                2'b01: q <= 10'b0010101011;
                2'b10: q <= 10'b0101010100;
                2'b11: q <= 10'b1010101011;
            endcase
        end else if (cnt == 0 || diff == 0) begin
            q <= {~qm[8], qm[8], qm[8] ? qm[7:0] : ~qm[7:0]};
            cnt <= qm[8] ? cnt + diff : cnt - diff;
        end else if ((cnt > 0 && diff > 0) || (cnt < 0 && diff < 0)) begin
            q <= {1'b1, qm[8], ~qm[7:0]};
            cnt <= cnt + (qm[8] ? 5'sd1 : 5'sd0) - diff;
        end else begin
            q <= {1'b0, qm[8], qm[7:0]};
            cnt <= cnt - (qm[8] ? 5'sd0 : 5'sd1) + diff;
        end
    end
endmodule
