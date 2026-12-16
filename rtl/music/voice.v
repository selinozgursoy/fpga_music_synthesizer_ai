// voice: one note. DDS oscillator reading a 1024-entry wavetable, times an
// attack / decay / sustain / release envelope.
//
// Sample timing: st0 advances the phase and the envelope, the wavetable
// read is registered, and st2 multiplies (wave x envelope) into `sample`.
// The note is held for `dur_ticks` ticks, then released.

module voice #(
    parameter MEM_DIR = "",
    parameter [14:0] ATTACK  = 15'd136,     // per sample: ~5 ms to full
    parameter [14:0] DECAY   = 15'd2,       // ~140 ms down to sustain
    parameter [14:0] SUSTAIN = 15'd19661,   // 60 %
    parameter [14:0] RELEASE = 15'd6        // ~110 ms from full to silent
) (
    input                    clk,
    input                    reset,
    input                    st0,           // new audio sample
    input                    st2,           // st0 delayed 2 cycles
    input                    tick,          // 16th-note tick (gated by pause)
    input                    note_on,
    input             [5:0]  note,
    input             [4:0]  dur_ticks,
    input                    all_off,
    output reg signed [15:0] sample,
    output                   active,        // making sound (incl. release)
    output                   gate,          // note still held
    output reg        [5:0]  cur_note
);
    reg [31:0] inc_rom  [0:63];
    reg [15:0] wave_rom [0:1023];
    initial begin
        $readmemh({MEM_DIR, "note_inc.mem"},  inc_rom);
        $readmemh({MEM_DIR, "wavetable.mem"}, wave_rom);
    end

    localparam E_IDLE = 3'd0, E_ATTACK = 3'd1, E_DECAY = 3'd2,
               E_SUSTAIN = 3'd3, E_RELEASE = 3'd4;

    reg [2:0]  env_state;
    reg [14:0] env;
    reg [31:0] phase;
    reg [4:0]  dur_left;
    reg [15:0] wave_q;

    assign active = (env_state != E_IDLE);
    assign gate   = (env_state == E_ATTACK) || (env_state == E_DECAY) ||
                    (env_state == E_SUSTAIN);

    always @(posedge clk)
        wave_q <= wave_rom[phase[31:22]];

    wire signed [15:0] wave_s = wave_q;
    wire signed [15:0] env_s  = {1'b0, env};
    wire signed [31:0] prod   = wave_s * env_s;

    always @(posedge clk) begin
        if (reset) begin
            env_state <= E_IDLE;
            env       <= 15'd0;
            phase     <= 32'd0;
            dur_left  <= 5'd0;
            cur_note  <= 6'd0;
            sample    <= 16'sd0;
        end else begin
            if (note_on) begin
                cur_note  <= note;
                dur_left  <= dur_ticks;
                env_state <= E_ATTACK;           // keep phase and level: no click
            end else begin
                if (all_off && gate)
                    env_state <= E_RELEASE;
                else if (tick && gate) begin
                    if (dur_left <= 5'd1)
                        env_state <= E_RELEASE;
                    dur_left <= dur_left - 5'd1;
                end

                if (st0) begin
                    phase <= phase + inc_rom[cur_note];
                    case (env_state)
                        E_ATTACK:
                            if (env >= 15'h7FFF - ATTACK) begin
                                env       <= 15'h7FFF;
                                env_state <= E_DECAY;
                            end else
                                env <= env + ATTACK;
                        E_DECAY:
                            if (env <= SUSTAIN + DECAY) begin
                                env       <= SUSTAIN;
                                env_state <= E_SUSTAIN;
                            end else
                                env <= env - DECAY;
                        E_RELEASE:
                            if (env <= RELEASE) begin
                                env       <= 15'd0;
                                env_state <= E_IDLE;
                            end else
                                env <= env - RELEASE;
                        default: ;
                    endcase
                end
            end

            if (st2)
                sample <= prod[30:15];            // (wave * env) >> 15
        end
    end

endmodule
