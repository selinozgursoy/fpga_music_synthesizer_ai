`timescale 1ns / 1ps
// voice: pitch (zero crossings vs the DDS increment), envelope shape, note
// length in ticks, release to silence, all_off. Also the 3-voice allocator.

module tb_voice;
    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;

    // one audio sample every 16 cycles; st2 = st0 delayed 2 cycles
    reg st0 = 0, st1 = 0, st2 = 0;
    integer sc = 0;
    always @(posedge clk) begin
        sc  <= (sc == 15) ? 0 : sc + 1;
        st0 <= (sc == 15);
        st1 <= st0;
        st2 <= st1;
    end

    reg tick = 0, note_on = 0, all_off = 0;
    reg [5:0] note = 0;
    reg [4:0] dur = 0;
    wire signed [15:0] s0, s1, s2;
    wire [2:0] active, gate;
    wire [17:0] notes;
    voices #(.MEM_DIR("mem/")) dut (.clk(clk), .reset(reset), .st0(st0), .st2(st2), .tick(tick),
        .note_on(note_on), .note(note), .dur_ticks(dur), .all_off(all_off),
        .s0(s0), .s1(s1), .s2(s2), .active(active), .gate(gate), .notes(notes));

    integer errors = 0, n, crossings, peak;
    reg signed [15:0] prev;
    real expect_cycles, inc;

    task play(input [5:0] nt, input [4:0] d);
        begin
            @(negedge clk); note = nt; dur = d; note_on = 1;
            @(negedge clk); note_on = 0;
        end
    endtask

    task samples(input integer k);
        integer i;
        begin
            for (i = 0; i < k; i = i + 1) begin
                @(posedge st2); @(negedge clk); @(negedge clk);   // sample updated after st2
                if (prev < 0 && s0 >= 0) crossings = crossings + 1;
                if (s0 > peak) peak = s0;
                prev = s0;
            end
        end
    endtask

    task do_tick;
        begin @(negedge clk) tick = 1; @(negedge clk) tick = 0; end
    endtask

    initial begin
        repeat (4) @(negedge clk);
        reset = 0;

        // ---- pitch and envelope of C4 (note 37) on voice 0
        play(6'd37, 5'd4);
        crossings = 0; peak = 0; prev = 0;
        samples(4800);
        inc = dut.v0.inc_rom[37];
        expect_cycles = inc * 4800.0 / 4294967296.0;
        if (crossings < expect_cycles - 1.5 || crossings > expect_cycles + 1.5) begin
            $display("ERROR pitch: %0d zero crossings, expected %f", crossings, expect_cycles);
            errors = errors + 1;
        end
        if (peak < 27000 || peak > 29600) begin
            $display("ERROR peak %0d, expected ~29490 (0.9 FS at full envelope)", peak);
            errors = errors + 1;
        end
        samples(2200);              // attack 241 + decay 6553 samples
        if (dut.v0.env !== 15'd19661 || !gate[0]) begin
            $display("ERROR: after 7000 samples envelope should be at sustain (19661), is %0d", dut.v0.env);
            errors = errors + 1;
        end
        // ---- note length: released after 4 ticks
        do_tick; do_tick; do_tick;
        if (!gate[0]) begin $display("ERROR: released early"); errors = errors + 1; end
        do_tick;
        @(negedge clk);
        if (gate[0] || !active[0]) begin $display("ERROR: should be releasing after 4 ticks"); errors = errors + 1; end
        samples(4000);
        if (active[0] || s0 !== 0) begin $display("ERROR: not silent after release"); errors = errors + 1; end

        // ---- allocator: idle voices first, then steal
        play(6'd40, 5'd16); play(6'd44, 5'd16); play(6'd47, 5'd16);
        @(negedge clk);
        if (notes !== {6'd47, 6'd44, 6'd40} || gate !== 3'b111) begin
            $display("ERROR allocator: notes %h gate %b", notes, gate); errors = errors + 1;
        end
        play(6'd52, 5'd16);                    // all held: steal voice 0
        @(negedge clk);
        if (notes[5:0] !== 6'd52) begin $display("ERROR: 4th note should steal voice 0"); errors = errors + 1; end
        // ---- all_off releases everything
        @(negedge clk) all_off = 1; @(negedge clk) all_off = 0;
        if (gate !== 3'b000 || active !== 3'b111) begin
            $display("ERROR all_off: gate %b active %b", gate, active); errors = errors + 1;
        end
        // a releasing voice is reused before an idle one is needed
        play(6'd30, 5'd2);
        @(negedge clk);
        if (gate !== 3'b001) begin $display("ERROR: should reuse a releasing voice (got gate %b)", gate); errors = errors + 1; end

        if (errors == 0) $display("PASS tb_voice");
        else             $display("FAIL tb_voice (%0d errors)", errors);
        $finish;
    end
endmodule
