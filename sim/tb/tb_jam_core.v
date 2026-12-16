`timescale 1ns / 1ps
// Whole-system smoke test of jam_core with a codec model (I2C slave + I2S
// clock master) and fast parameters (short debounce and codec waits, a fast
// BCLK, 12 samples per tick). Presses buttons like a user:
//   next x3 (song 4, Frere Jacques), play, jam (arm while playing)
// and checks:
//   - the codec gets its 13 register writes and reports ready
//   - every song note played matches the song ROM, in order
//   - the model graded the song (hits counter moved)
//   - at the end of the song the AI takes over and plays 24 notes, all in range
//   - the audio reaching the codec is not silent and is identical in L and R
//   - video: hsync/vsync counts over one frame, status reaches the pixel side
module tb_jam_core;
    reg clk = 0, pclk = 0;
    always #5  clk  = ~clk;                  // 100 MHz
    always #20 pclk = ~pclk;                 // 25 MHz
    reg reset = 1, preset = 1;
    reg [3:0] btn = 0;

    wire bclk, lrclk, sdata, scl_o, sda_o;
    tri1 scl, sda;
    assign scl = scl_o ? 1'bz : 1'b0;
    assign sda = sda_o ? 1'bz : 1'b0;
    wire [3:0] led;
    wire [2:0] rgb0, rgb1;
    wire [9:0] tb_, tg_, tr_;

    jam_core #(.MEM_DIR("mem/"), .DEBOUNCE(20), .POWERUP_CYCLES(1000), .CLOCK_CYCLES(500),
               .I2C_QUARTER(25), .SIM_SPT(12)) dut (
        .clk(clk), .reset(reset), .pclk(pclk), .preset(preset), .btn(btn), .sw(2'b01),
        .bclk(bclk), .lrclk(lrclk), .sdata(sdata), .scl_o(scl_o), .sda_o(sda_o), .sda_i(sda),
        .led(led), .rgb0(rgb0), .rgb1(rgb1), .tmds_b(tb_), .tmds_g(tg_), .tmds_r(tr_));

    i2c_slave_model #(.ADDR(7'h3B)) codec_i2c (.scl(scl), .sda(sda));
    codec_clock_model #(.BCLK_HALF_NS(50.0)) codec_i2s (.bclk(bclk), .lrclk(lrclk), .sdata(sdata));

    integer errors = 0;
    task press(input integer b);
        begin
            @(negedge clk) btn[b] = 1'b1;
            repeat (100) @(negedge clk);
            btn[b] = 1'b0;
            repeat (100) @(negedge clk);
        end
    endtask

    // ---- watch the notes
    integer song_notes = 0, jam_notes = 0, song_len = 0, k;
    integer start;
    always @(posedge clk) if (dut.note_on) begin
        if (!dut.in_jam) begin
            if (dut.on_note !== dut.rom.rom[start + song_notes][15:10]) begin
                errors = errors + 1;
                $display("ERROR song note %0d: played %0d, ROM has %0d", song_notes, dut.on_note,
                         dut.rom.rom[start + song_notes][15:10]);
            end
            song_notes = song_notes + 1;
        end else begin
            if (dut.on_note < 13 || dut.on_note > 75) begin
                errors = errors + 1;
                $display("ERROR jam note %0d out of range: %0d", jam_notes, dut.on_note);
            end
            jam_notes = jam_notes + 1;
        end
    end

    // ---- watch the audio at the codec
    integer loud = 0, lr_diff = 0, peak = 0, frames_seen = 0, v;
    always @(negedge lrclk) begin
        #120;                                 // right word complete
        frames_seen = frames_seen + 1;
        v = $signed(codec_i2s.left[31:16]);
        if (v < 0) v = -v;
        if (v > 500) loud = loud + 1;
        if (v > peak) peak = v;
        if (codec_i2s.left !== codec_i2s.right) lr_diff = lr_diff + 1;
    end

    // ---- watch the video
    integer hs_pulses = 0, vs_pulses = 0, pix_jam = 0;
    reg hs_d = 1, vs_d = 1;
    always @(posedge pclk) begin
        hs_d <= dut.vid.hs0; vs_d <= dut.vid.vs0;
        if (hs_d && !dut.vid.hs0) hs_pulses = hs_pulses + 1;
        if (vs_d && !dut.vid.vs0) vs_pulses = vs_pulses + 1;
        if (dut.p_mode == 2'd2) pix_jam = 1;
    end

    integer hits_at_end, t0;
    initial begin
        repeat (5) @(negedge clk); reset = 0;
        repeat (2) @(negedge pclk); preset = 0;

        wait (dut.codec_ok);
        @(negedge clk);
        if (codec_i2c.ntrans != 13 || dut.codec_err) begin
            $display("ERROR codec: %0d writes, error %b", codec_i2c.ntrans, dut.codec_err);
            errors = errors + 1;
        end
        if (!led[3]) begin $display("ERROR: codec LED off"); errors = errors + 1; end

        press(1); press(1); press(1);         // song 4
        start = dut.song_start;
        for (k = 0; dut.rom.rom[start + k] != 16'd0; k = k + 1) ;
        song_len = k;
        press(0);                             // play
        if (dut.mode !== 2'd1 || !led[0]) begin $display("ERROR: not playing"); errors = errors + 1; end
        press(2);                             // arm the jam
        if (!dut.jam_armed) begin $display("ERROR: jam not armed"); errors = errors + 1; end

        wait (dut.in_jam);
        hits_at_end = dut.hits;
        $display("song %0d done: %0d/%0d notes, model hits %0d, t = %0t", dut.song, song_notes,
                 song_len, hits_at_end, $time);
        if (song_notes != song_len) begin $display("ERROR: song length"); errors = errors + 1; end
        if (hits_at_end == 0) begin $display("ERROR: model never graded/hit"); errors = errors + 1; end

        t0 = $time;
        wait (jam_notes >= 24);
        $display("AI played %0d notes, t = %0t", jam_notes, $time);
        if (dut.mode !== 2'd2 || !led[1]) begin $display("ERROR: not in jam mode"); errors = errors + 1; end

        // ~17 ms simulated: about one video frame (exact timing is in tb_video)
        if (vs_pulses < 1 || hs_pulses < 500) begin
            $display("ERROR video: %0d vsync, %0d hsync", vs_pulses, hs_pulses); errors = errors + 1;
        end
        if (!pix_jam) begin $display("ERROR: jam status never reached the video side"); errors = errors + 1; end
        if (loud < 100) begin $display("ERROR audio: only %0d loud frames of %0d", loud, frames_seen); errors = errors + 1; end
        if (lr_diff != 0) begin $display("ERROR audio: L != R in %0d frames", lr_diff); errors = errors + 1; end
        $display("audio: %0d frames, %0d above 500, peak %0d; video: %0d hsync, %0d vsync",
                 frames_seen, loud, peak, hs_pulses, vs_pulses);

        press(2);                             // stop the jam
        if (dut.mode !== 2'd0) begin $display("ERROR: jam did not stop"); errors = errors + 1; end

        if (errors == 0) $display("PASS tb_jam_core");
        else             $display("FAIL tb_jam_core (%0d errors)", errors);
        $finish;
    end

    initial begin
        #200_000_000;
        $display("FAIL tb_jam_core (timeout: %0d song notes, %0d jam notes)", song_notes, jam_notes);
        $finish;
    end
endmodule
