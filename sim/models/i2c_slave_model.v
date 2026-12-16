`timescale 1ns / 1ps
// Behavioral I2C slave for simulation: ACKs its address and every following
// byte, records all bytes of each write transaction (up to 64 x 8 bytes).
module i2c_slave_model #(
    parameter [6:0] ADDR = 7'h3B
) (
    input  scl,
    inout  sda
);
    reg sda_low = 1'b0;
    assign sda = sda_low ? 1'b0 : 1'bz;

    reg [7:0] sh;
    integer   nbits, nbytes, ntrans;
    reg       active, selected;
    reg [7:0] data [0:511];          // [trans*8 + byte]
    integer   len  [0:63];

    initial begin ntrans = 0; active = 0; end

    // START: SDA falls while SCL high; STOP: SDA rises while SCL high
    always @(negedge sda) if (scl === 1'b1) begin
        active = 1; selected = 0; nbits = 0; nbytes = 0;
    end
    always @(posedge sda) if (scl === 1'b1 && active) begin
        active = 0;
        if (selected) begin len[ntrans] = nbytes; ntrans = ntrans + 1; end
    end

    always @(posedge scl) if (active) begin
        if (nbits < 8) begin
            sh = {sh[6:0], (sda === 1'b0) ? 1'b0 : 1'b1};
            nbits = nbits + 1;
        end else begin
            nbits = 0;                   // the ACK clock
        end
    end

    always @(negedge scl) if (active) begin
        if (nbits == 8) begin
            if (nbytes == 0) selected = (sh[7:1] == ADDR) && !sh[0];
            if (selected) begin
                data[ntrans*8 + nbytes] = sh;
                nbytes = nbytes + 1;
                sda_low = 1'b1;          // ACK
            end
        end else begin
            sda_low = 1'b0;
        end
    end
endmodule
