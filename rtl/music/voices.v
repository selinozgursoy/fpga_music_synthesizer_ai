// voices: three voices plus the allocator. A new note goes to an idle
// voice, else to one that is releasing, else it steals voices in turn.

module voices #(
    parameter MEM_DIR = ""
) (
    input                clk,
    input                reset,
    input                st0,
    input                st2,
    input                tick,
    input                note_on,
    input         [5:0]  note,
    input         [4:0]  dur_ticks,
    input                all_off,
    output signed [15:0] s0, s1, s2,
    output        [2:0]  active,
    output        [2:0]  gate,
    output        [17:0] notes            // {voice2, voice1, voice0}
);
    reg [1:0] rr;
    reg [2:0] sel;

    always @(*) begin
        if      (!active[0]) sel = 3'b001;
        else if (!active[1]) sel = 3'b010;
        else if (!active[2]) sel = 3'b100;
        else if (!gate[0])   sel = 3'b001;
        else if (!gate[1])   sel = 3'b010;
        else if (!gate[2])   sel = 3'b100;
        else                 sel = (rr == 2'd0) ? 3'b001 : (rr == 2'd1) ? 3'b010 : 3'b100;
    end

    always @(posedge clk)
        if (reset)
            rr <= 2'd0;
        else if (note_on && (&gate))
            rr <= (rr == 2'd2) ? 2'd0 : rr + 2'd1;

    voice #(.MEM_DIR(MEM_DIR)) v0 (.clk(clk), .reset(reset), .st0(st0), .st2(st2), .tick(tick),
        .note_on(note_on & sel[0]), .note(note), .dur_ticks(dur_ticks), .all_off(all_off),
        .sample(s0), .active(active[0]), .gate(gate[0]), .cur_note(notes[5:0]));
    voice #(.MEM_DIR(MEM_DIR)) v1 (.clk(clk), .reset(reset), .st0(st0), .st2(st2), .tick(tick),
        .note_on(note_on & sel[1]), .note(note), .dur_ticks(dur_ticks), .all_off(all_off),
        .sample(s1), .active(active[1]), .gate(gate[1]), .cur_note(notes[11:6]));
    voice #(.MEM_DIR(MEM_DIR)) v2 (.clk(clk), .reset(reset), .st0(st0), .st2(st2), .tick(tick),
        .note_on(note_on & sel[2]), .note(note), .dur_ticks(dur_ticks), .all_off(all_off),
        .sample(s2), .active(active[2]), .gate(gate[2]), .cur_note(notes[17:12]));

endmodule
