// mode_ctrl: what the player is doing.
//
//   IDLE  stopped at the start of the current song
//   SONG  playing the song (the AI predicts along and keeps score)
//   JAM   the AI is playing: each note it predicts is played and fed back
//
// play  IDLE -> SONG (from the top); otherwise pause / resume
// next  next song, back to IDLE, clears the AI's history
// jam   arm / disarm jam mode. Armed: when the song ends the AI takes over.
//       Pressed in IDLE: the AI starts right away (from the last song it
//       heard, or from a seed note after `next`). Disarming stops a jam.
// temp  cycle the sampling temperature 0..3

module mode_ctrl (
    input            clk,
    input            reset,
    input            btn_play,
    input            btn_next,
    input            btn_jam,
    input            btn_temp,
    input            song_done,
    output reg [1:0] mode,
    output reg       paused,
    output reg [1:0] song,
    output reg       jam_armed,
    output reg [1:0] temp_level,
    output reg       restart,           // pulse: rewind the song
    output reg       lm_clear,          // pulse: clear the AI's history and score
    output reg       all_off            // pulse: release all voices
);
    localparam IDLE = 2'd0, SONG = 2'd1, JAM = 2'd2;

    always @(posedge clk) begin
        restart  <= 1'b0;
        lm_clear <= 1'b0;
        all_off  <= 1'b0;
        if (reset) begin
            mode       <= IDLE;
            paused     <= 1'b0;
            song       <= 2'd0;
            jam_armed  <= 1'b0;
            temp_level <= 2'd1;
            restart    <= 1'b1;
            lm_clear   <= 1'b1;
        end else begin
            if (btn_temp)
                temp_level <= temp_level + 2'd1;

            if (btn_next) begin
                song     <= song + 2'd1;
                mode     <= IDLE;
                paused   <= 1'b0;
                restart  <= 1'b1;
                lm_clear <= 1'b1;
                all_off  <= 1'b1;
            end else begin
                case (mode)
                    IDLE: begin
                        if (btn_play) begin
                            mode     <= SONG;
                            paused   <= 1'b0;
                            restart  <= 1'b1;
                            lm_clear <= 1'b1;
                        end else if (btn_jam) begin
                            jam_armed <= !jam_armed;
                            if (!jam_armed) begin
                                mode   <= JAM;
                                paused <= 1'b0;
                            end
                        end
                    end
                    SONG: begin
                        if (btn_play) begin
                            paused  <= !paused;
                            all_off <= !paused;
                        end else if (btn_jam) begin
                            jam_armed <= !jam_armed;
                        end else if (song_done) begin
                            mode    <= jam_armed ? JAM : IDLE;
                            if (!jam_armed)
                                restart <= 1'b1;
                        end
                    end
                    JAM: begin
                        if (btn_play) begin
                            paused  <= !paused;
                            all_off <= !paused;
                        end else if (btn_jam) begin
                            jam_armed <= 1'b0;
                            mode      <= IDLE;
                            paused    <= 1'b0;
                            restart   <= 1'b1;
                            all_off   <= 1'b1;
                        end
                    end
                    default: mode <= IDLE;
                endcase
            end
        end
    end

endmodule
