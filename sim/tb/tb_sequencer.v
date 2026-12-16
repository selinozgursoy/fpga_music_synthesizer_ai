`timescale 1ns / 1ps
// Song playback + jam mode, end to end through mode_ctrl, song_rom,
// sequencer and note_lm. Compares every note the sequencer starts (note and
// duration) with ml/vectors.py (sim/vectors/jam_<case>.txt):
// the song's notes in order, then the AI's notes.
//   vvp build/tb_sequencer +case=twinkle_t2

module tb_sequencer;

    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg reset = 1'b1;

    reg btn_play = 0, btn_next = 0, btn_jam = 0, btn_temp = 0;
    reg [31:0] jam_seed = 0;

    wire [1:0] mode, song, temp_level;
    wire paused, jam_armed, restart, lm_clear, all_off, song_done;
    mode_ctrl mc (.clk(clk), .reset(reset), .btn_play(btn_play), .btn_next(btn_next),
        .btn_jam(btn_jam), .btn_temp(btn_temp), .song_done(song_done), .mode(mode),
        .paused(paused), .song(song), .jam_armed(jam_armed), .temp_level(temp_level),
        .restart(restart), .lm_clear(lm_clear), .all_off(all_off));

    // 16th-note tick every 6000 cycles (the model needs ~1.75k per note)
    reg tick = 0;
    integer tcount = 0;
    always @(posedge clk) begin
        tick <= 1'b0;
        if (!paused && mode != 2'd0) begin
            tcount <= tcount + 1;
            if (tcount == 5999) begin tcount <= 0; tick <= 1'b1; end
        end
    end

    wire [9:0] rom_addr, start;
    wire [15:0] rom_data, spt;
    song_rom #(.MEM_DIR("mem/")) rom (.clk(clk), .addr(rom_addr), .data(rom_data), .song(song),
        .start_addr(start), .samples_per_tick(spt), .name_idx(6'd0), .name_char());

    wire ev_valid, ev_grade, lm_reseed, lm_valid, lm_busy, lm_done;
    wire [5:0] ev_note, lm_note;
    wire [3:0] ev_wait, ev_dur, lm_wait, lm_dur;
    wire [1:0] ev_temp;
    wire [6:0] hits;
    note_lm #(.MEM_DIR("mem/")) lm (.clk(clk), .reset(reset | lm_clear),
        .ev_valid(ev_valid), .ev_note(ev_note), .ev_wait(ev_wait), .ev_dur(ev_dur),
        .ev_grade(ev_grade), .ev_temp(ev_temp), .reseed(lm_reseed), .seed(jam_seed),
        .pred_note(lm_note), .pred_wait(lm_wait), .pred_dur(lm_dur), .pred_valid(lm_valid),
        .hits(hits), .done(lm_done), .busy(lm_busy));

    wire note_on, next_valid, in_jam;
    wire [5:0] on_note, next_note;
    wire [4:0] on_ticks;
    sequencer seq (.clk(clk), .reset(reset), .mode(mode), .paused(paused), .restart(restart),
        .song_start(start), .tick(tick), .temp_level(temp_level), .jam_seed(jam_seed),
        .rom_addr(rom_addr), .rom_data(rom_data),
        .ev_valid(ev_valid), .ev_note(ev_note), .ev_wait(ev_wait), .ev_dur(ev_dur),
        .ev_grade(ev_grade), .ev_temp(ev_temp), .lm_reseed(lm_reseed),
        .lm_note(lm_note), .lm_wait(lm_wait), .lm_dur(lm_dur), .lm_valid(lm_valid),
        .lm_busy(lm_busy), .lm_done(lm_done),
        .note_on(note_on), .on_note(on_note), .on_ticks(on_ticks),
        .song_done(song_done), .next_note(next_note), .next_valid(next_valid), .in_jam(in_jam));

    function [4:0] dur_ticks(input integer c);
        case (c)
            0: dur_ticks = 1;  1: dur_ticks = 2;  2: dur_ticks = 3;  3: dur_ticks = 4;
            4: dur_ticks = 6;  5: dur_ticks = 8;  6: dur_ticks = 12; default: dur_ticks = 16;
        endcase
    endfunction

    task press(input integer which);
        begin
            @(negedge clk);
            case (which)
                0: btn_play = 1; 1: btn_next = 1; 2: btn_jam = 1; 3: btn_temp = 1;
            endcase
            @(negedge clk);
            btn_play = 0; btn_next = 0; btn_jam = 0; btn_temp = 0;
            repeat (3) @(negedge clk);
        end
    endtask

    reg [1023:0] casename;
    reg [8*80-1:0] fname;
    integer fd, rc, sidx, temp, seedv, n_song, n_jam, cold, i, total, got, errors, timeout;
    integer exp_note [0:1023];
    integer exp_dur  [0:1023];
    reg saw_done, saw_jam;

    // record every note the sequencer starts
    always @(posedge clk) begin
        if (note_on) begin
            if (got < total) begin
                if (on_note !== exp_note[got][5:0] || on_ticks !== dur_ticks(exp_dur[got])) begin
                    errors = errors + 1;
                    if (errors <= 10)
                        $display("MISMATCH note %0d (%s): got note %0d ticks %0d, want note %0d ticks %0d",
                                 got, (got < n_song) ? "song" : "jam", on_note, on_ticks,
                                 exp_note[got], dur_ticks(exp_dur[got]));
                end
                if (got >= n_song && !in_jam) begin
                    errors = errors + 1;
                    $display("ERROR: note %0d should come from the AI", got);
                end
            end
            got = got + 1;
        end
        if (song_done) saw_done = 1;
        if (in_jam)    saw_jam = 1;
    end

    initial begin
        if (!$value$plusargs("case=%s", casename)) casename = "twinkle_t2";
        $sformat(fname, "sim/vectors/jam_%0s.txt", casename);
        fd = $fopen(fname, "r");
        if (fd == 0) begin $display("FAIL: cannot open %0s", fname); $finish; end
        rc = $fscanf(fd, "%d %d %d %d %d %d\n", sidx, temp, seedv, n_song, n_jam, cold);
        total = n_song + n_jam;
        for (i = 0; i < total; i = i + 1)
            rc = $fscanf(fd, "%d %d\n", exp_note[i], exp_dur[i]);
        $fclose(fd);

        got = 0; errors = 0; saw_done = 0; saw_jam = 0;
        jam_seed = seedv;
        repeat (4) @(negedge clk);
        reset = 0;
        repeat (4) @(negedge clk);

        // temperature level: reset value is 1
        while (temp_level != temp) press(3);
        if (cold) begin
            press(2);                         // jam from nothing
        end else begin
            for (i = 0; i < sidx; i = i + 1) press(1);
            press(0);                         // play the song
            press(2);                         // arm jam: AI takes over at the end
        end

        timeout = 0;
        while (got < total && timeout < 20000000) begin
            @(negedge clk);
            timeout = timeout + 1;
        end

        if (!cold && !saw_done) begin errors = errors + 1; $display("ERROR: song never finished"); end
        if (!saw_jam)          begin errors = errors + 1; $display("ERROR: never entered jam mode"); end
        if (got < total)       begin errors = errors + 1; $display("ERROR: only %0d of %0d notes", got, total); end
        $display("tb_sequencer %0s: %0d song + %0d AI notes, %0d errors, final hit counter %0d",
                 casename, n_song, n_jam, errors, hits);
        if (errors == 0) $display("PASS tb_sequencer %0s", casename);
        else             $display("FAIL tb_sequencer %0s", casename);
        $finish;
    end

endmodule
