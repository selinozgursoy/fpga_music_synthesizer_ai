`timescale 1ns / 1ps
// video_out: one full frame. Checks sync timing (800 x 525, 96/2 sync
// widths), 640 x 480 active pixels, the TMDS stream decodes back to the
// pipeline's RGB and syncs, every text row reads as expected for a known
// status, and a few pixels: a glyph, the waveform line, the background.
module tb_video;
    reg clk = 0;
    always #20 clk = ~clk;                       // 25 MHz
    reg reset = 1;
    wire [9:0] saddr, tb, tg, tr;
    reg signed [7:0] sdata = 8'sd40;             // flat waveform at +40 -> y = 300

    video_out #(.MEM_DIR("mem/")) dut (
        .pclk(clk), .reset(reset),
        .mode(2'd1), .paused(1'b0), .armed(1'b1), .temp(2'd1), .echo_on(1'b1), .song(2'd1),
        .prev_notes({6'd44, 6'd41, 6'd37}), .now_notes({6'd44, 6'd41, 6'd37}), .now_gate(3'b101),
        .next_note(6'd39), .next_valid(1'b1), .ai_note(6'd39), .ai_valid(1'b1),
        .hits(7'd87), .codec_ok(1'b1), .codec_err(1'b0),
        .scope_addr(saddr), .scope_data(sdata), .tmds_b(tb), .tmds_g(tg), .tmds_r(tr));

    // ---- expected text (note 37 = C4, 39 = D4, 41 = E4, 44 = G4)
    reg [8*40-1:0] want [0:29];
    reg [8*40-1:0] got;
    integer r, c, errors = 0;

    function [7:0] decode(input [9:0] w);
        reg [7:0] b; integer k;
        begin
            b = w[9] ? ~w[7:0] : w[7:0];
            decode[0] = b[0];
            for (k = 1; k < 8; k = k + 1) decode[k] = w[8] ? (b[k] ^ b[k-1]) : ~(b[k] ^ b[k-1]);
        end
    endfunction

    // stage-4 reference: what the encoders were given one cycle earlier
    reg [23:0] rgb4; reg de4, hs4, vs4;
    always @(posedge clk) begin rgb4 <= dut.rgb3; de4 <= dut.de3; hs4 <= dut.hs3; vs4 <= dut.vs3; end

    integer n, de_count, hs_low, vs_low, line_hs, tm_err, frame_pix;
    reg [23:0] pix [0:307199];
    initial begin
        want[1]  = "   FPGA AI JAM  -  ON-CHIP NOTE MODEL   ";
        want[3]  = "SONG 2  TWINKLE TWINKLE                 ";
        want[4]  = "MODE  PLAYING            TEMP 0.6       ";
        want[5]  = "JAM ARMED                ECHO ON        ";
        want[7]  = "PREV  C4  E4  G4                        ";
        want[8]  = "NOW   C4      G4                        ";
        want[9]  = "NEXT  D4                                ";
        want[10] = "AI    D4    HITS  87%                   ";
        want[28] = "B0 PLAY B1 SONG B2 JAM B3 TEMP SW0 ECHO ";
        want[29] = "CODEC OK                                ";
        for (r = 0; r < 30; r = r + 1)
            if (r != 1 && r != 3 && r != 4 && r != 5 && !(r >= 7 && r <= 10) && r < 28)
                want[r] = "                                        ";

        repeat (3) @(negedge clk); reset = 0;

        // ---- text, read straight from screen_text (combinational)
        force dut.st.row = 0; force dut.st.col = 0;
        for (r = 0; r < 30; r = r + 1) begin
            for (c = 0; c < 40; c = c + 1) begin
                force dut.st.row = r; force dut.st.col = c; #1;
                got[8*(39-c) +: 8] = (dut.st.ascii < 8'h20) ? " " : dut.st.ascii;
            end
            if (got !== want[r]) begin
                errors = errors + 1;
                $display("ERROR row %0d:\n  got  [%0s]\n  want [%0s]", r, got, want[r]);
            end
        end
        release dut.st.row; release dut.st.col;

        // ---- one frame
        @(posedge dut.frame);
        de_count = 0; hs_low = 0; vs_low = 0; tm_err = 0; line_hs = 0;
        for (n = 0; n < 800 * 525; n = n + 1) begin
            @(posedge clk); #1;
            if (dut.de0) de_count = de_count + 1;
            if (!dut.hs0) hs_low = hs_low + 1;
            if (!dut.vs0) vs_low = vs_low + 1;
            if (dut.de3) pix[dut.y3 * 640 + dut.x3] = dut.rgb3;
            if (n > 10) begin
                if (de4) begin
                    if (decode(tb) !== rgb4[7:0] || decode(tg) !== rgb4[15:8] || decode(tr) !== rgb4[23:16])
                        tm_err = tm_err + 1;
                end else begin
                    if (tb !== ({vs4, hs4} == 2'b00 ? 10'b1101010100 : {vs4, hs4} == 2'b01 ? 10'b0010101011 :
                                {vs4, hs4} == 2'b10 ? 10'b0101010100 : 10'b1010101011))
                        tm_err = tm_err + 1;
                end
            end
        end
        if (de_count != 640 * 480) begin $display("ERROR: %0d active pixels", de_count); errors = errors + 1; end
        if (hs_low != 96 * 525)    begin $display("ERROR: hsync low %0d clocks", hs_low); errors = errors + 1; end
        if (vs_low != 2 * 800)     begin $display("ERROR: vsync low %0d clocks", vs_low); errors = errors + 1; end
        if (tm_err != 0)           begin $display("ERROR: %0d TMDS words wrong", tm_err); errors = errors + 1; end

        // ---- pixels: 'F' of FPGA at row 1, col 3: glyph row 0 = .#####.. (cols 1..5)
        if (pix[16 * 640 + 48] !== 24'h0A0A1C) begin $display("ERROR: F col 0 should be background"); errors = errors + 1; end
        if (pix[16 * 640 + 50] !== 24'h00E0FF) begin $display("ERROR: F col 1 should be cyan"); errors = errors + 1; end
        if (pix[300 * 640 + 100] !== 24'h40FF80) begin $display("ERROR: waveform pixel missing at y=300"); errors = errors + 1; end
        if (pix[310 * 640 + 100] !== 24'h0A0A1C) begin $display("ERROR: background expected at y=310"); errors = errors + 1; end
        if (pix[320 * 640 + 100] !== 24'h303060) begin $display("ERROR: axis line expected at y=320"); errors = errors + 1; end

        if (errors == 0) $display("PASS tb_video (frame timing, TMDS, 30 text rows, pixels)");
        else             $display("FAIL tb_video (%0d errors)", errors);
        $finish;
    end
endmodule
