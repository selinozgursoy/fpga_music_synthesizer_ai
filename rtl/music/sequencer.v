// sequencer: decides when each note starts.
//
// Every note event carries a wait (ticks since the previous note started)
// and a duration. The sequencer holds one pending event and fires it once
// enough ticks have passed since the last onset. The pending event comes
// from the song ROM (SONG mode) or from the language model's prediction
// (JAM mode), so the song player and the AI share one timing engine.
//
// SONG: fetch entry -> wait -> fire -> next entry ... until the 0 entry.
//       Events go to note_lm with grade = 1, temperature 0 (prediction).
// JAM:  wait for note_lm to be idle, reseed its RNG, then play its current
//       prediction; every fired note goes back to note_lm (grade = 0, the
//       chosen temperature) and the next prediction becomes the pending
//       event. With no history (cold start) the first note is C4.

module sequencer (
    input             clk,
    input             reset,
    input      [1:0]  mode,              // 0 IDLE, 1 SONG, 2 JAM
    input             paused,
    input             restart,           // rewind to song_start
    input      [9:0]  song_start,
    input             tick,
    input      [1:0]  temp_level,
    input      [31:0] jam_seed,

    // song ROM
    output     [9:0]  rom_addr,
    input      [15:0] rom_data,

    // note_lm
    output reg        ev_valid,
    output reg [5:0]  ev_note,
    output reg [3:0]  ev_wait,
    output reg [3:0]  ev_dur,
    output reg        ev_grade,
    output reg [1:0]  ev_temp,
    output reg        lm_reseed,
    input      [5:0]  lm_note,
    input      [3:0]  lm_wait,
    input      [3:0]  lm_dur,
    input             lm_valid,
    input             lm_busy,
    input             lm_done,

    // voices
    output reg        note_on,
    output reg [5:0]  on_note,
    output reg [4:0]  on_ticks,

    output reg        song_done,         // pulse: reached the end of the song
    output     [5:0]  next_note,         // the pending note (display)
    output            next_valid,
    output reg        in_jam             // currently generating
);
    localparam MODE_IDLE = 2'd0, MODE_SONG = 2'd1, MODE_JAM = 2'd2;
    localparam SEED_NOTE = 6'd37, SEED_DUR = 4'd3;

    localparam S_STOP  = 3'd0,   // nothing to do
               S_FETCH = 3'd1,   // song address out
               S_READ  = 3'd2,   // song data valid
               S_PEND  = 3'd3,   // holding the next event, waiting for its time
               S_JSYNC = 3'd4,   // jam: wait for the model to be idle
               S_JSEED = 3'd5,   // jam: RNG reseeded, take the prediction
               S_JWAIT = 3'd6,   // jam: waiting for the next prediction
               S_DONE  = 3'd7;   // song finished

    reg [2:0] state;
    reg [9:0] ptr;
    reg [4:0] ticks_since;       // ticks since the last onset (saturates)
    reg [5:0] p_note;
    reg [3:0] p_wait, p_dur;

    assign rom_addr   = ptr;
    assign next_note  = p_note;
    assign next_valid = (state == S_PEND);

    // code -> ticks (see ml/music.py)
    function [4:0] wait_ticks(input [3:0] c);
        case (c)
            4'd0: wait_ticks = 5'd0;   4'd1: wait_ticks = 5'd1;
            4'd2: wait_ticks = 5'd2;   4'd3: wait_ticks = 5'd3;
            4'd4: wait_ticks = 5'd4;   4'd5: wait_ticks = 5'd5;
            4'd6: wait_ticks = 5'd6;   4'd7: wait_ticks = 5'd8;
            4'd8: wait_ticks = 5'd10;  4'd9: wait_ticks = 5'd12;
            4'd10: wait_ticks = 5'd14; default: wait_ticks = 5'd16;
        endcase
    endfunction

    function [4:0] dur_ticks(input [3:0] c);
        case (c)
            4'd0: dur_ticks = 5'd1;   4'd1: dur_ticks = 5'd2;
            4'd2: dur_ticks = 5'd3;   4'd3: dur_ticks = 5'd4;
            4'd4: dur_ticks = 5'd6;   4'd5: dur_ticks = 5'd8;
            4'd6: dur_ticks = 5'd12;  default: dur_ticks = 5'd16;
        endcase
    endfunction

    wire jam      = (mode == MODE_JAM);
    wire time_up  = (ticks_since >= wait_ticks(p_wait));
    wire can_fire = (state == S_PEND) && !paused && time_up &&
                    (jam ? 1'b1 : (mode == MODE_SONG));

    // Fire the pending event (or the seed note) this cycle
    reg       fire;
    reg [5:0] f_note;
    reg [3:0] f_wait, f_dur;
    always @(*) begin
        fire   = can_fire;
        f_note = p_note;
        f_wait = p_wait;
        f_dur  = p_dur;
        if (state == S_JSEED && !lm_valid) begin
            fire   = 1'b1;
            f_note = SEED_NOTE;
            f_wait = 4'd0;
            f_dur  = SEED_DUR;
        end
    end

    always @(posedge clk) begin
        ev_valid  <= 1'b0;
        note_on   <= 1'b0;
        song_done <= 1'b0;
        lm_reseed <= 1'b0;

        if (reset) begin
            state       <= S_STOP;
            ptr         <= 10'd0;
            ticks_since <= 5'd0;
            p_note      <= 6'd0;
            p_wait      <= 4'd0;
            p_dur       <= 4'd0;
            in_jam      <= 1'b0;
        end else begin
            // ticks since the last onset
            if (fire)
                ticks_since <= 5'd0;
            else if (tick && ticks_since != 5'd31)
                ticks_since <= ticks_since + 5'd1;

            if (fire) begin
                note_on  <= 1'b1;
                on_note  <= f_note;
                on_ticks <= dur_ticks(f_dur);
                ev_valid <= 1'b1;
                ev_note  <= f_note;
                ev_wait  <= f_wait;
                ev_dur   <= f_dur;
                ev_grade <= !jam;
                ev_temp  <= jam ? temp_level : 2'd0;
            end

            if (restart) begin
                ptr         <= song_start;
                ticks_since <= 5'd0;
                in_jam      <= 1'b0;
                state       <= (mode == MODE_SONG) ? S_FETCH : S_STOP;
            end else if (mode == MODE_IDLE) begin
                in_jam <= 1'b0;
                state  <= S_STOP;
            end else if (jam && !in_jam) begin
                in_jam <= 1'b1;
                state  <= S_JSYNC;
            end else begin
                case (state)
                    S_STOP:  if (mode == MODE_SONG) state <= S_FETCH;
                    S_FETCH: state <= S_READ;
                    S_READ: begin
                        if (rom_data == 16'd0) begin
                            song_done <= 1'b1;
                            state     <= S_DONE;
                        end else begin
                            p_note <= rom_data[15:10];
                            p_wait <= rom_data[9:6];
                            p_dur  <= rom_data[5:2];
                            state  <= S_PEND;
                        end
                    end
                    S_PEND: if (fire) begin
                        if (jam) begin
                            state <= S_JWAIT;
                        end else begin
                            ptr   <= ptr + 10'd1;
                            state <= S_FETCH;
                        end
                    end
                    S_JSYNC: if (!lm_busy) begin
                        lm_reseed <= 1'b1;
                        state     <= S_JSEED;
                    end
                    S_JSEED: begin
                        if (lm_valid) begin
                            p_note <= lm_note;
                            p_wait <= lm_wait;
                            p_dur  <= lm_dur;
                            state  <= S_PEND;
                        end else begin
                            state  <= S_JWAIT;    // seed note fired above
                        end
                    end
                    S_JWAIT: if (lm_done) begin
                        p_note <= lm_note;
                        p_wait <= lm_wait;
                        p_dur  <= lm_dur;
                        state  <= S_PEND;
                    end
                    S_DONE: ;                     // wait for mode_ctrl
                    default: state <= S_STOP;
                endcase
            end
        end
    end

endmodule
