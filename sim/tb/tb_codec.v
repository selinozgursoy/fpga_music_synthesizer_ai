`timescale 1ns / 1ps
// codec_init + i2c_master against an I2C slave model: the 13 register writes
// arrive in order with the right bytes, every byte is ACKed, `done` rises.
// Then a codec at the wrong address: `error` must be reported.
module tb_codec;
    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;

    wire scl_o, sda_o, scl_o2, sda_o2, done, error, done2, error2;
    tri1 scl, sda, scl2, sda2;               // pull-ups
    assign scl = scl_o ? 1'bz : 1'b0;
    assign sda = sda_o ? 1'bz : 1'b0;
    assign scl2 = scl_o2 ? 1'bz : 1'b0;
    assign sda2 = sda_o2 ? 1'bz : 1'b0;

    codec_init #(.POWERUP_CYCLES(1000), .CLOCK_CYCLES(500), .QUARTER(25)) dut (
        .clk(clk), .reset(reset), .done(done), .error(error),
        .scl_o(scl_o), .sda_o(sda_o), .sda_i(sda));
    i2c_slave_model #(.ADDR(7'h3B)) codec (.scl(scl), .sda(sda));

    codec_init #(.POWERUP_CYCLES(1000), .CLOCK_CYCLES(500), .QUARTER(25)) dut2 (
        .clk(clk), .reset(reset), .done(done2), .error(error2),
        .scl_o(scl_o2), .sda_o(sda_o2), .sda_i(sda2));
    i2c_slave_model #(.ADDR(7'h38)) wrong (.scl(scl2), .sda(sda2));

    reg [31:0] expect [0:12];
    integer i, errors = 0;
    initial begin
        expect[0]  = 32'h76_4000_01; expect[1]  = 32'h76_4015_01; expect[2]  = 32'h76_401C_21;
        expect[3]  = 32'h76_401E_41; expect[4]  = 32'h76_4023_E7; expect[5]  = 32'h76_4024_E7;
        expect[6]  = 32'h76_4025_E7; expect[7]  = 32'h76_4026_E7; expect[8]  = 32'h76_4029_03;
        expect[9]  = 32'h76_402A_03; expect[10] = 32'h76_40F2_01; expect[11] = 32'h76_40F9_7F;
        expect[12] = 32'h76_40FA_03;
        repeat (3) @(negedge clk); reset = 0;
        wait (done && done2);
        repeat (10) @(negedge clk);
        if (codec.ntrans != 13) begin $display("ERROR: %0d transactions", codec.ntrans); errors = errors + 1; end
        for (i = 0; i < 13; i = i + 1)
            if (codec.len[i] != 4 ||
                {codec.data[i*8], codec.data[i*8+1], codec.data[i*8+2], codec.data[i*8+3]} !== expect[i]) begin
                $display("ERROR write %0d: %h %h %h %h (len %0d), expected %h", i, codec.data[i*8],
                         codec.data[i*8+1], codec.data[i*8+2], codec.data[i*8+3], codec.len[i], expect[i]);
                errors = errors + 1;
            end
        if (error)   begin $display("ERROR: NACK reported with the right address"); errors = errors + 1; end
        if (!error2) begin $display("ERROR: wrong address not detected"); errors = errors + 1; end
        if (errors == 0) $display("PASS tb_codec (13 register writes, ACKed)");
        else             $display("FAIL tb_codec");
        $finish;
    end
endmodule
