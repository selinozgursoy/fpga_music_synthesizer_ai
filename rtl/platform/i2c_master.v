// i2c_master: writes one 4-byte I2C transaction (device address + write,
// register address high, register address low, data), which is the form
// of every ADAU1761 register write. Open-drain: *_o = 0 pulls the line low,
// 1 releases it (pull-ups make it high). Reports a missing ACK.
//
// One SCL period = 4 x QUARTER clocks (QUARTER = 250 -> 100 kHz at 100 MHz).

module i2c_master #(
    parameter QUARTER = 250
) (
    input             clk,
    input             reset,
    input             start,
    input      [31:0] bytes,              // first byte in [31:24]
    output reg        busy,
    output reg        nack,               // a byte was not acknowledged
    output reg        scl_o,
    output reg        sda_o,
    input             sda_i
);
    localparam IDLE = 2'd0, START = 2'd1, BITS = 2'd2, STOP = 2'd3;

    reg [1:0]  state;
    reg [15:0] qcount;
    reg [1:0]  phase;                     // quarter of the current SCL period
    reg [31:0] shreg;
    reg [5:0]  bitn;                      // 0..35: 4 bytes x (8 data + ACK)
    wire       qtick   = (qcount == QUARTER - 1);
    wire       ack_bit = (bitn == 6'd8) || (bitn == 6'd17) || (bitn == 6'd26) || (bitn == 6'd35);

    always @(posedge clk) begin
        if (reset) begin
            state  <= IDLE;
            busy   <= 1'b0;
            nack   <= 1'b0;
            scl_o  <= 1'b1;
            sda_o  <= 1'b1;
            qcount <= 16'd0;
            phase  <= 2'd0;
        end else begin
            qcount <= (state == IDLE || qtick) ? 16'd0 : qcount + 16'd1;
            case (state)
                IDLE: begin
                    scl_o <= 1'b1;
                    sda_o <= 1'b1;
                    if (start) begin
                        busy  <= 1'b1;
                        nack  <= 1'b0;
                        shreg <= bytes;
                        phase <= 2'd0;
                        state <= START;
                    end
                end
                START: if (qtick) begin           // SDA falls while SCL is high
                    phase <= phase + 2'd1;
                    case (phase)
                        2'd0: sda_o <= 1'b0;
                        2'd1: scl_o <= 1'b0;
                        2'd3: begin bitn <= 6'd0; state <= BITS; end
                        default: ;
                    endcase
                end
                BITS: if (qtick) begin
                    phase <= phase + 2'd1;
                    case (phase)
                        2'd0: begin                // SCL low: put the bit out
                            if (ack_bit) sda_o <= 1'b1;
                            else begin
                                sda_o <= shreg[31];
                                shreg <= {shreg[30:0], 1'b0};
                            end
                        end
                        2'd1: scl_o <= 1'b1;
                        2'd2: if (ack_bit && sda_i) nack <= 1'b1;   // sample mid-high
                        2'd3: begin
                            scl_o <= 1'b0;
                            if (bitn == 6'd35) state <= STOP;
                            bitn <= bitn + 6'd1;
                        end
                    endcase
                end
                STOP: if (qtick) begin            // SDA rises while SCL is high
                    phase <= phase + 2'd1;
                    case (phase)
                        2'd0: sda_o <= 1'b0;
                        2'd1: scl_o <= 1'b1;
                        2'd2: sda_o <= 1'b1;
                        2'd3: begin busy <= 1'b0; state <= IDLE; end
                    endcase
                end
            endcase
        end
    end

endmodule
