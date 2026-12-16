// screen_text: the character at (row, col) of the 40 x 30 text screen.
//
//  row  1   FPGA AI JAM  -  ON-CHIP NOTE MODEL
//  row  3   SONG 2  TWINKLE TWINKLE
//  row  4   MODE  PLAYING                 TEMP 0.6
//  row  5   JAM ARMED                     ECHO ON
//  row  7   PREV  C4  E4  G4      last 3 notes started
//  row  8   NOW   C4  E4  G4      notes held by the 3 voices
//  row  9   NEXT  D4              next note of the song, or the AI's pick
//  row 10   AI    D4    HITS  87% model's guess; hits in its last 100 guesses
//  rows 12-27 waveform (drawn by video_out)
//  row 28   button help
//  row 29   codec status
//
// Row templates are fixed 40-character strings; fields are filled in from
// the status inputs. Note names come from mem/note_name.mem and song titles
// from mem/song_name.mem. Output is ASCII; codes below 0x20 draw as blank.

module screen_text #(
    parameter MEM_DIR = ""
) (
    input      [4:0]  row,
    input      [5:0]  col,
    input      [1:0]  mode,          // 0 stopped, 1 song, 2 jam
    input             paused,
    input             armed,
    input      [1:0]  temp,
    input             echo_on,
    input      [1:0]  song,
    input      [17:0] prev_notes,    // {oldest, middle, newest}
    input      [17:0] now_notes,     // {voice2, voice1, voice0}
    input      [2:0]  now_gate,
    input      [5:0]  next_note,
    input             next_valid,
    input      [5:0]  ai_note,
    input             ai_valid,
    input      [6:0]  hits,
    input             codec_ok,
    input             codec_err,
    output reg [7:0]  ascii
);
    reg [23:0] note_name [0:63];
    reg [7:0]  song_name [0:63];
    initial begin
        $readmemh({MEM_DIR, "note_name.mem"}, note_name);
        $readmemh({MEM_DIR, "song_name.mem"}, song_name);
    end

    reg [319:0] tpl;
    always @(*) begin
        case (row)
            5'd1: tpl = "   FPGA AI JAM  -  ON-CHIP NOTE MODEL   ";
            5'd3: tpl = "SONG                                    ";
            5'd4: tpl = "MODE                     TEMP           ";
            5'd5: tpl = "                         ECHO           ";
            5'd7: tpl = "PREV                                    ";
            5'd8: tpl = "NOW                                     ";
            5'd9: tpl = "NEXT                                    ";
            5'd10: tpl = "AI                                      ";
            5'd28: tpl = "B0 PLAY B1 SONG B2 JAM B3 TEMP SW0 ECHO ";
            default: tpl = 320'd0;
        endcase
    end
    wire [7:0] tpl_char = tpl[8*(39 - col) +: 8];

    // ---- which note (if any) is shown in this cell: cols 6-8, 10-12, 14-16
    reg [5:0] nsel;
    reg [1:0] npos;
    reg       nfield;
    always @(*) begin
        nfield = 1'b0;
        nsel   = 6'd0;
        npos   = 2'd0;
        if (col >= 6'd6 && col <= 6'd16 && col != 6'd9 && col != 6'd13) begin
            npos = (col < 6'd9) ? col - 6'd6 : (col < 6'd13) ? col - 6'd10 : col - 6'd14;
            case (row)
                5'd7: begin
                    nfield = 1'b1;
                    nsel = (col < 6'd9) ? prev_notes[5:0] : (col < 6'd13) ? prev_notes[11:6] : prev_notes[17:12];
                end
                5'd8: begin
                    nfield = 1'b1;
                    nsel = (col < 6'd9)  ? (now_gate[0] ? now_notes[5:0]   : 6'd0) :
                           (col < 6'd13) ? (now_gate[1] ? now_notes[11:6]  : 6'd0) :
                                           (now_gate[2] ? now_notes[17:12] : 6'd0);
                end
                5'd9:  begin nfield = (col < 6'd9); nsel = next_valid ? next_note : 6'd0; end
                5'd10: begin nfield = (col < 6'd9); nsel = ai_valid   ? ai_note   : 6'd0; end
                default: ;
            endcase
        end
    end
    wire [23:0] nm = note_name[nsel];
    wire [7:0]  note_char = (npos == 2'd0) ? nm[23:16] : (npos == 2'd1) ? nm[15:8] : nm[7:0];

    // ---- hits 0..100 as "nnn%"
    wire       h100 = (hits >= 7'd100);
    wire [6:0] hr   = h100 ? hits - 7'd100 : hits;
    wire [3:0] tens = (hr >= 7'd90) ? 4'd9 : (hr >= 7'd80) ? 4'd8 : (hr >= 7'd70) ? 4'd7 :
                      (hr >= 7'd60) ? 4'd6 : (hr >= 7'd50) ? 4'd5 : (hr >= 7'd40) ? 4'd4 :
                      (hr >= 7'd30) ? 4'd3 : (hr >= 7'd20) ? 4'd2 : (hr >= 7'd10) ? 4'd1 : 4'd0;
    wire [6:0] ones = hr - {tens, 3'b000} - {2'b00, tens, 1'b0};

    // character i of a 10-character word
    function [7:0] pick(input [8*10-1:0] s, input [5:0] i);
        pick = s[8*(9 - i) +: 8];
    endfunction

    reg [8*10-1:0] mode_word;
    always @(*) begin
        case (mode)
            2'd1:    mode_word = paused ? "PAUSED    " : "PLAYING   ";
            2'd2:    mode_word = paused ? "JAM PAUSED" : "AI JAM    ";
            default: mode_word = "STOPPED   ";
        endcase
    end
    wire [8*10-1:0] temp_word = (temp == 2'd0) ? "0.0       " : (temp == 2'd1) ? "0.6       " :
                                (temp == 2'd2) ? "0.9       " : "1.3       ";
    wire [3:0] name_col = col[3:0] - 4'd8;          // cols 8..23 -> 0..15

    always @(*) begin
        ascii = tpl_char;
        if (nfield)
            ascii = note_char;
        else case (row)
            5'd3: begin
                if (col == 6'd5) ascii = 8'h31 + {6'd0, song};
                if (col >= 6'd8 && col < 6'd24) ascii = song_name[{song, name_col}];
            end
            5'd4: begin
                if (col >= 6'd6 && col < 6'd16)  ascii = pick(mode_word, col - 6'd6);
                if (col >= 6'd30 && col < 6'd33) ascii = pick(temp_word, col - 6'd30);
            end
            5'd5: begin
                if (col < 6'd9) ascii = pick(armed ? "JAM ARMED " : "JAM OFF   ", col);
                if (col >= 6'd30 && col < 6'd33) ascii = pick(echo_on ? "ON        " : "OFF       ", col - 6'd30);
            end
            5'd10: begin
                if (mode == 2'd2) begin
                    if (col >= 6'd12 && col < 6'd22) ascii = pick("GENERATING", col - 6'd12);
                end else begin
                    if (col >= 6'd12 && col < 6'd16) ascii = pick("HITS      ", col - 6'd12);
                    if (col == 6'd17) ascii = h100 ? "1" : " ";
                    if (col == 6'd18) ascii = (h100 || tens != 4'd0) ? 8'h30 + {4'd0, tens} : " ";
                    if (col == 6'd19) ascii = 8'h30 + {1'b0, ones};
                    if (col == 6'd20) ascii = "%";
                end
            end
            5'd29: begin
                if (col < 6'd10) ascii = pick(codec_err ? "CODEC ERR " : codec_ok ? "CODEC OK  " : "CODEC WAIT", col);
            end
            default: ;
        endcase
    end
endmodule
