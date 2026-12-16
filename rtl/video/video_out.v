// video_out: everything on the pixel clock. Timing -> text and waveform ->
// RGB -> three TMDS encoders (to the serializers in the top level).
//
// Pipeline (stage = pixel clock):
//   0  video_timing: x, y, syncs; scope RAM address = x
//   1  screen_text picks the character for the 16x16 cell (8x8 font, 2x)
//   2  font ROM row read; scope sample arrives
//   3  pixel colour
//   4  TMDS words
// The sync signals are delayed by the same number of stages.

module video_out #(
    parameter MEM_DIR = ""
) (
    input               pclk,
    input               reset,
    // status (already on the pixel clock)
    input        [1:0]  mode,
    input               paused,
    input               armed,
    input        [1:0]  temp,
    input               echo_on,
    input        [1:0]  song,
    input        [17:0] prev_notes,
    input        [17:0] now_notes,
    input        [2:0]  now_gate,
    input        [5:0]  next_note,
    input               next_valid,
    input        [5:0]  ai_note,
    input               ai_valid,
    input        [6:0]  hits,
    input               codec_ok,
    input               codec_err,
    // waveform buffer (1-cycle read)
    output       [9:0]  scope_addr,
    input  signed [7:0] scope_data,
    // to the serializers: blue (+syncs), green, red
    output       [9:0]  tmds_b,
    output       [9:0]  tmds_g,
    output       [9:0]  tmds_r
);
    localparam SCOPE_TOP = 10'd192, SCOPE_BOT = 10'd448, SCOPE_MID = 10'd320;

    reg [7:0] font [0:511];
    initial $readmemh({MEM_DIR, "font.mem"}, font);

    // ---------------- stage 0
    wire [9:0] x0, y0;
    wire de0, hs0, vs0, frame;
    video_timing vt (.clk(pclk), .reset(reset), .x(x0), .y(y0), .de(de0), .hs(hs0), .vs(vs0), .frame(frame));
    assign scope_addr = x0;

    wire [7:0] ascii;
    screen_text #(.MEM_DIR(MEM_DIR)) st (
        .row(y0[8:4]), .col(x0[9:4]),
        .mode(mode), .paused(paused), .armed(armed), .temp(temp), .echo_on(echo_on), .song(song),
        .prev_notes(prev_notes), .now_notes(now_notes), .now_gate(now_gate),
        .next_note(next_note), .next_valid(next_valid), .ai_note(ai_note), .ai_valid(ai_valid),
        .hits(hits), .codec_ok(codec_ok), .codec_err(codec_err), .ascii(ascii));

    // ---------------- stage 1
    reg [7:0] ascii1;
    reg [9:0] x1, y1;
    reg de1, hs1, vs1;
    always @(posedge pclk) begin
        ascii1 <= ascii;
        x1 <= x0; y1 <= y0; de1 <= de0; hs1 <= hs0; vs1 <= vs0;
    end

    // ---------------- stage 2
    wire       printable = (ascii1 >= 8'h20) && (ascii1 < 8'h60);
    wire [5:0] glyph     = printable ? ascii1[5:0] - 6'h20 : 6'd0;
    reg [7:0]  font_q;
    reg signed [7:0] sv2;
    reg [9:0]  x2, y2;
    reg de2, hs2, vs2;
    always @(posedge pclk) begin
        font_q <= font[{glyph, y1[3:1]}];
        sv2    <= scope_data;
        x2 <= x1; y2 <= y1; de2 <= de1; hs2 <= hs1; vs2 <= vs1;
    end

    // ---------------- stage 3
    wire text_px = font_q[3'd7 - x2[3:1]];
    wire [9:0] line_y = SCOPE_MID - {{3{sv2[7]}}, sv2[7:1]};      // +-64 px
    reg  [9:0] prev_y;                                       // previous pixel's line
    wire [9:0] py = (x2 == 10'd0) ? line_y : prev_y;         // no join across lines
    wire [9:0] lo = (py < line_y) ? py : line_y;
    wire [9:0] hi = (py < line_y) ? line_y : py;
    wire in_scope = (y2 >= SCOPE_TOP) && (y2 < SCOPE_BOT);
    wire scope_px = in_scope && (y2 >= lo) && (y2 <= hi);
    wire axis_px  = in_scope && (y2 == SCOPE_MID || x2 == 10'd0 || x2 == 10'd639 ||
                                 y2 == SCOPE_TOP || y2 == SCOPE_BOT - 10'd1);
    wire [4:0] row2 = y2[8:4];

    reg [23:0] rgb3;
    reg [9:0]  x3, y3;
    reg de3, hs3, vs3;
    always @(posedge pclk) begin
        prev_y <= line_y;
        if (!de2)
            rgb3 <= 24'h000000;
        else if (text_px)
            rgb3 <= (row2 == 5'd1)  ? 24'h00E0FF :           // title: cyan
                    (row2 == 5'd10) ? 24'hFF60C0 :           // AI line: pink
                    (row2 >= 5'd28) ? 24'hA0A0A0 :           // help: grey
                                      24'hFFFFFF;
        else if (scope_px)
            rgb3 <= 24'h40FF80;                              // waveform: green
        else if (axis_px)
            rgb3 <= 24'h303060;
        else
            rgb3 <= 24'h0A0A1C;                              // background
        x3 <= x2; y3 <= y2; de3 <= de2; hs3 <= hs2; vs3 <= vs2;
    end

    // ---------------- stage 4: TMDS (syncs ride on the blue channel)
    tmds_encoder eb (.clk(pclk), .reset(reset), .de(de3), .d(rgb3[7:0]),   .c0(hs3), .c1(vs3), .q(tmds_b));
    tmds_encoder eg (.clk(pclk), .reset(reset), .de(de3), .d(rgb3[15:8]),  .c0(1'b0), .c1(1'b0), .q(tmds_g));
    tmds_encoder er (.clk(pclk), .reset(reset), .de(de3), .d(rgb3[23:16]), .c0(1'b0), .c1(1'b0), .q(tmds_r));

endmodule
