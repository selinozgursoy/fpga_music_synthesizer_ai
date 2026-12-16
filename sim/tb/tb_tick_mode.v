`timescale 1ns / 1ps
// tick_gen (tempo, enable) and mode_ctrl (every button in every mode).
module tb_tick_mode;
    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;
    integer errors = 0, ticks, i;

    // ---- tick_gen
    reg en = 0, st = 0;
    wire tick;
    tick_gen tg (.clk(clk), .reset(reset), .enable(en), .sample_tick(st),
                 .samples_per_tick(16'd5), .tick(tick));
    always @(posedge clk) if (tick) ticks = ticks + 1;

    // ---- mode_ctrl
    reg bp = 0, bn = 0, bj = 0, bt = 0, done = 0;
    wire [1:0] mode, song, temp;
    wire paused, armed, restart, clear, off;
    mode_ctrl mc (.clk(clk), .reset(reset), .btn_play(bp), .btn_next(bn), .btn_jam(bj),
        .btn_temp(bt), .song_done(done), .mode(mode), .paused(paused), .song(song),
        .jam_armed(armed), .temp_level(temp), .restart(restart), .lm_clear(clear), .all_off(off));

    task pulse(input integer which);
        begin
            @(negedge clk);
            case (which) 0: bp = 1; 1: bn = 1; 2: bj = 1; 3: bt = 1; 4: done = 1; endcase
            @(negedge clk); bp = 0; bn = 0; bj = 0; bt = 0; done = 0;
            @(negedge clk);
        end
    endtask

    task check(input [1:0] m, input p, input a, input [1:0] s, input [8*24-1:0] what);
        if (mode !== m || paused !== p || armed !== a || song !== s) begin
            $display("ERROR %0s: mode %0d paused %b armed %b song %0d", what, mode, paused, armed, song);
            errors = errors + 1;
        end
    endtask

    initial begin
        ticks = 0;
        repeat (3) @(negedge clk); reset = 0;
        // 50 samples at 5 samples/tick -> 10 ticks; disabled -> none
        en = 1;
        for (i = 0; i < 50; i = i + 1) begin @(negedge clk) st = 1; @(negedge clk) st = 0; end
        repeat (3) @(negedge clk);
        if (ticks != 10) begin $display("ERROR: %0d ticks, expected 10", ticks); errors = errors + 1; end
        en = 0; ticks = 0;
        for (i = 0; i < 20; i = i + 1) begin @(negedge clk) st = 1; @(negedge clk) st = 0; end
        repeat (3) @(negedge clk);
        if (ticks != 0) begin $display("ERROR: ticks while disabled"); errors = errors + 1; end

        check(0, 0, 0, 0, "after reset");
        if (temp !== 1) begin $display("ERROR: temperature should start at level 1"); errors = errors + 1; end
        pulse(0); check(1, 0, 0, 0, "play");
        pulse(0); check(1, 1, 0, 0, "pause");
        pulse(0); check(1, 0, 0, 0, "resume");
        pulse(4); check(0, 0, 0, 0, "song end, not armed");
        pulse(0); pulse(2); check(1, 0, 1, 0, "armed while playing");
        pulse(4); check(2, 0, 1, 0, "song end -> jam");
        pulse(0); check(2, 1, 1, 0, "pause jam");
        pulse(0); check(2, 0, 1, 0, "resume jam");
        pulse(2); check(0, 0, 0, 0, "disarm stops jam");
        pulse(2); check(2, 0, 1, 0, "jam from idle");
        pulse(1); check(0, 0, 1, 1, "next song");
        pulse(2); check(0, 0, 0, 1, "disarm in idle");
        pulse(3); pulse(3); pulse(3);
        if (temp !== 0) begin $display("ERROR: temperature should wrap to 0"); errors = errors + 1; end
        if (errors == 0) $display("PASS tb_tick_mode");
        else             $display("FAIL tb_tick_mode (%0d errors)", errors);
        $finish;
    end
endmodule
