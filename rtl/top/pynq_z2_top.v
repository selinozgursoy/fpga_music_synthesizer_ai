// pynq_z2_top: board wrapper for the PYNQ-Z2 (xc7z020clg400-1).
// Clocking, I/O buffers and HDMI serializers around jam_core. This is the
// only file that uses Xilinx primitives.
//
// MMCM from the 125 MHz board clock (VCO 1000 MHz):
//   CLKOUT0  12.288 MHz  codec MCLK (1000 / 81.375; 256 x 48 kHz)
//   CLKOUT1 100     MHz  system clock
//   CLKOUT2  25     MHz  pixel clock
//   CLKOUT3 125     MHz  TMDS bit clock / 2 (10:1 DDR serializers)

module pynq_z2_top (
    input        sysclk,                // H16, 125 MHz
    input  [3:0] btn,
    input  [1:0] sw,
    output [3:0] led,
    output       led4_r, led4_g, led4_b,
    output       led5_r, led5_g, led5_b,

    // ADAU1761 audio codec
    output       ac_mclk,
    output       ac_adr0,
    output       ac_adr1,
    inout        ac_scl,
    inout        ac_sda,
    input        ac_bclk,
    input        ac_lrclk,
    output       ac_sdata,              // to the codec's DAC serial input

    // HDMI out
    output       hdmi_clk_p, hdmi_clk_n,
    output [2:0] hdmi_d_p,
    output [2:0] hdmi_d_n
);
    // ------------------------------------------------------------ clocks
    wire clkfb, mclk_u, clk_u, pclk_u, sclk_u, locked;
    MMCME2_BASE #(
        .CLKIN1_PERIOD    (8.0),
        .DIVCLK_DIVIDE    (1),
        .CLKFBOUT_MULT_F  (8.0),
        .CLKOUT0_DIVIDE_F (81.375),
        .CLKOUT1_DIVIDE   (10),
        .CLKOUT2_DIVIDE   (40),
        .CLKOUT3_DIVIDE   (8)
    ) mmcm (
        .CLKIN1(sysclk), .CLKFBIN(clkfb), .CLKFBOUT(clkfb), .CLKFBOUTB(),
        .CLKOUT0(mclk_u), .CLKOUT0B(), .CLKOUT1(clk_u), .CLKOUT1B(),
        .CLKOUT2(pclk_u), .CLKOUT2B(), .CLKOUT3(sclk_u), .CLKOUT3B(),
        .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .LOCKED(locked), .PWRDWN(1'b0), .RST(1'b0)
    );
    wire mclk, clk, pclk, sclk;
    BUFG b0 (.I(mclk_u), .O(mclk));
    BUFG b1 (.I(clk_u),  .O(clk));
    BUFG b2 (.I(pclk_u), .O(pclk));
    BUFG b3 (.I(sclk_u), .O(sclk));

    // resets: held until the MMCM locks, released synchronously per domain
    (* ASYNC_REG = "TRUE" *) reg [3:0] rst_sys = 4'hF;
    (* ASYNC_REG = "TRUE" *) reg [3:0] rst_pix = 4'hF;
    always @(posedge clk  or negedge locked) rst_sys <= !locked ? 4'hF : {rst_sys[2:0], 1'b0};
    always @(posedge pclk or negedge locked) rst_pix <= !locked ? 4'hF : {rst_pix[2:0], 1'b0};
    wire reset  = rst_sys[3];
    wire preset = rst_pix[3];

    // MCLK out through an output DDR flop (clean clock forwarding)
    ODDR #(.DDR_CLK_EDGE("SAME_EDGE")) mclk_oddr (
        .C(mclk), .CE(1'b1), .D1(1'b1), .D2(1'b0), .R(1'b0), .S(1'b0), .Q(ac_mclk));

    // ------------------------------------------------------------ codec I/O
    assign ac_adr0 = 1'b1;               // I2C address 0x3B
    assign ac_adr1 = 1'b1;
    wire scl_o, sda_o;
    assign ac_scl = scl_o ? 1'bz : 1'b0; // open drain
    assign ac_sda = sda_o ? 1'bz : 1'b0;

    // ------------------------------------------------------------ the design
    wire [9:0] tmds_b, tmds_g, tmds_r;
    wire [2:0] rgb0, rgb1;
    // .mem tables are read relative to the repo root (scripts/build.tcl runs there)
    jam_core #(.MEM_DIR("mem/")) core (
        .clk(clk), .reset(reset), .pclk(pclk), .preset(preset),
        .btn(btn), .sw(sw),
        .bclk(ac_bclk), .lrclk(ac_lrclk), .sdata(ac_sdata),
        .scl_o(scl_o), .sda_o(sda_o), .sda_i(ac_sda),
        .led(led), .rgb0(rgb0), .rgb1(rgb1),
        .tmds_b(tmds_b), .tmds_g(tmds_g), .tmds_r(tmds_r));
    assign {led4_r, led4_g, led4_b} = rgb0;
    assign {led5_r, led5_g, led5_b} = rgb1;

    // ------------------------------------------------------------ HDMI (DVI)
    // OSERDESE2 reset: synchronous to the pixel clock, a few cycles after lock
    tmds_serializer s_b (.pclk(pclk), .sclk(sclk), .reset(preset), .d(tmds_b),       .p(hdmi_d_p[0]), .n(hdmi_d_n[0]));
    tmds_serializer s_g (.pclk(pclk), .sclk(sclk), .reset(preset), .d(tmds_g),       .p(hdmi_d_p[1]), .n(hdmi_d_n[1]));
    tmds_serializer s_r (.pclk(pclk), .sclk(sclk), .reset(preset), .d(tmds_r),       .p(hdmi_d_p[2]), .n(hdmi_d_n[2]));
    tmds_serializer s_c (.pclk(pclk), .sclk(sclk), .reset(preset), .d(10'b0000011111), .p(hdmi_clk_p),  .n(hdmi_clk_n));

endmodule


// tmds_serializer: 10:1 DDR serializer (two cascaded OSERDESE2) and a
// differential output buffer. Bit 0 goes out first.
module tmds_serializer (
    input        pclk,                  // word clock (CLKDIV)
    input        sclk,                  // 5 x pclk, DDR
    input        reset,
    input  [9:0] d,
    output       p,
    output       n
);
    wire shift1, shift2, oq;
    OSERDESE2 #(
        .DATA_RATE_OQ("DDR"), .DATA_RATE_TQ("SDR"), .DATA_WIDTH(10),
        .SERDES_MODE("MASTER"), .TRISTATE_WIDTH(1)
    ) master (
        .OQ(oq), .OFB(), .TQ(), .TFB(), .SHIFTOUT1(), .SHIFTOUT2(), .TBYTEOUT(),
        .CLK(sclk), .CLKDIV(pclk),
        .D1(d[0]), .D2(d[1]), .D3(d[2]), .D4(d[3]), .D5(d[4]), .D6(d[5]), .D7(d[6]), .D8(d[7]),
        .OCE(1'b1), .RST(reset), .SHIFTIN1(shift1), .SHIFTIN2(shift2),
        .T1(1'b0), .T2(1'b0), .T3(1'b0), .T4(1'b0), .TBYTEIN(1'b0), .TCE(1'b0)
    );
    OSERDESE2 #(
        .DATA_RATE_OQ("DDR"), .DATA_RATE_TQ("SDR"), .DATA_WIDTH(10),
        .SERDES_MODE("SLAVE"), .TRISTATE_WIDTH(1)
    ) slave (
        .OQ(), .OFB(), .TQ(), .TFB(), .SHIFTOUT1(shift1), .SHIFTOUT2(shift2), .TBYTEOUT(),
        .CLK(sclk), .CLKDIV(pclk),
        .D1(1'b0), .D2(1'b0), .D3(d[8]), .D4(d[9]), .D5(1'b0), .D6(1'b0), .D7(1'b0), .D8(1'b0),
        .OCE(1'b1), .RST(reset), .SHIFTIN1(1'b0), .SHIFTIN2(1'b0),
        .T1(1'b0), .T2(1'b0), .T3(1'b0), .T4(1'b0), .TBYTEIN(1'b0), .TCE(1'b0)
    );
    OBUFDS #(.IOSTANDARD("TMDS_33")) ob (.I(oq), .O(p), .OB(n));
endmodule
