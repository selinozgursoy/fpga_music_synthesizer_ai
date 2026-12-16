// jam_core: the whole design without any FPGA primitives, so it simulates
// as is. Two clocks: clk (100 MHz: audio, music, model, codec control) and
// pclk (25 MHz: video). The top level adds the clocking and the I/O buffers.
//
//   buttons -> debounce -> mode_ctrl -> sequencer <-> note_lm
//                                          |
//                          song_rom -------+--> voices -> audio_fx -> i2s_out -> codec
//   codec_init -> I2C                                        |
//                                                            v
//   status (2-flop sync) ----------------------> video_out <- scope_buffer -> TMDS words
//
// Audio timing: i2s_out pulses sample_tick once per 48 kHz frame (st0).
// The strobe chain st1..st6 sequences voice -> mix -> echo -> output.

module jam_core #(
    parameter MEM_DIR        = "",
    parameter DEBOUNCE       = 1000000,       // 10 ms
    parameter POWERUP_CYCLES = 2000000,       // codec: 20 ms
    parameter CLOCK_CYCLES   = 500000,        // codec: 5 ms
    parameter I2C_QUARTER    = 250,           // 100 kHz
    parameter SIM_SPT        = 0              // simulation only: samples per tick (0 = from ROM)
) (
    input         clk,
    input         reset,                      // synchronous to clk
    input         pclk,
    input         preset,                     // synchronous to pclk

    input  [3:0]  btn,                        // raw buttons: play, next, jam, temp
    input  [1:0]  sw,                         // echo on, echo long

    // codec
    input         bclk,
    input         lrclk,
    output        sdata,
    output        scl_o,
    output        sda_o,
    input         sda_i,

    // board LEDs
    output [3:0]  led,
    output [2:0]  rgb0,                       // {r, g, b}
    output [2:0]  rgb1,

    // TMDS words for the serializers
    output [9:0]  tmds_b,
    output [9:0]  tmds_g,
    output [9:0]  tmds_r
);
    // ------------------------------------------------------------ controls
    wire [3:0] press;
    genvar i;
    generate
        for (i = 0; i < 4; i = i + 1) begin : db
            debounce #(.CYCLES(DEBOUNCE)) d (.clk(clk), .reset(reset), .btn(btn[i]),
                                              .level(), .press(press[i]));
        end
    endgenerate

    reg [1:0] sw_s0, sw_s;
    always @(posedge clk) begin sw_s0 <= sw; sw_s <= sw_s0; end

    wire [1:0] mode, song, temp_level;
    wire       paused, jam_armed, restart, lm_clear, all_off, song_done;
    mode_ctrl mc (
        .clk(clk), .reset(reset),
        .btn_play(press[0]), .btn_next(press[1]), .btn_jam(press[2]), .btn_temp(press[3]),
        .song_done(song_done), .mode(mode), .paused(paused), .song(song), .jam_armed(jam_armed),
        .temp_level(temp_level), .restart(restart), .lm_clear(lm_clear), .all_off(all_off));

    // ------------------------------------------------------------ audio clock
    wire sample_tick;
    reg  st1, st2, st3, st4, st5, st6;
    always @(posedge clk) begin
        st1 <= sample_tick; st2 <= st1; st3 <= st2; st4 <= st3; st5 <= st4; st6 <= st5;
    end

    // ------------------------------------------------------------ songs
    wire [9:0]  rom_addr, song_start;
    wire [15:0] rom_data, spt;
    song_rom #(.MEM_DIR(MEM_DIR)) rom (
        .clk(clk), .addr(rom_addr), .data(rom_data), .song(song),
        .start_addr(song_start), .samples_per_tick(spt), .name_idx(6'd0), .name_char());

    wire tick;
    wire [15:0] spt_used = (SIM_SPT != 0) ? SIM_SPT : spt;
    tick_gen tg (.clk(clk), .reset(reset | restart), .enable(mode != 2'd0 && !paused),
                 .sample_tick(sample_tick), .samples_per_tick(spt_used), .tick(tick));

    // free-running counter: its value when the jam starts seeds the sampler
    reg [31:0] entropy;
    always @(posedge clk) entropy <= reset ? 32'd0 : entropy + 32'd1;

    // ------------------------------------------------------------ sequencer + model
    wire       ev_valid, ev_grade, lm_reseed, lm_valid, lm_busy, lm_done;
    wire [5:0] ev_note, lm_note;
    wire [3:0] ev_wait, ev_dur, lm_wait, lm_dur;
    wire [1:0] ev_temp;
    wire [6:0] hits;
    note_lm #(.MEM_DIR(MEM_DIR)) lm (
        .clk(clk), .reset(reset | lm_clear),
        .ev_valid(ev_valid), .ev_note(ev_note), .ev_wait(ev_wait), .ev_dur(ev_dur),
        .ev_grade(ev_grade), .ev_temp(ev_temp), .reseed(lm_reseed), .seed(entropy),
        .pred_note(lm_note), .pred_wait(lm_wait), .pred_dur(lm_dur), .pred_valid(lm_valid),
        .hits(hits), .done(lm_done), .busy(lm_busy));

    wire       note_on, next_valid, in_jam;
    wire [5:0] on_note, next_note;
    wire [4:0] on_ticks;
    sequencer seq (
        .clk(clk), .reset(reset), .mode(mode), .paused(paused), .restart(restart),
        .song_start(song_start), .tick(tick), .temp_level(temp_level), .jam_seed(entropy),
        .rom_addr(rom_addr), .rom_data(rom_data),
        .ev_valid(ev_valid), .ev_note(ev_note), .ev_wait(ev_wait), .ev_dur(ev_dur),
        .ev_grade(ev_grade), .ev_temp(ev_temp), .lm_reseed(lm_reseed),
        .lm_note(lm_note), .lm_wait(lm_wait), .lm_dur(lm_dur), .lm_valid(lm_valid),
        .lm_busy(lm_busy), .lm_done(lm_done),
        .note_on(note_on), .on_note(on_note), .on_ticks(on_ticks),
        .song_done(song_done), .next_note(next_note), .next_valid(next_valid), .in_jam(in_jam));

    // ------------------------------------------------------------ synth
    wire signed [15:0] s0, s1, s2, sample_out;
    wire [2:0]  active, gate;
    wire [17:0] notes;
    voices #(.MEM_DIR(MEM_DIR)) vs (
        .clk(clk), .reset(reset), .st0(sample_tick), .st2(st2), .tick(tick),
        .note_on(note_on), .note(on_note), .dur_ticks(on_ticks), .all_off(all_off),
        .s0(s0), .s1(s1), .s2(s2), .active(active), .gate(gate), .notes(notes));

    audio_fx fx (
        .clk(clk), .reset(reset), .st4(st4), .st5(st5), .st6(st6),
        .v0(s0), .v1(s1), .v2(s2), .echo_on(sw_s[0]), .echo_long(sw_s[1]), .sample_out(sample_out));

    i2s_out i2s (.clk(clk), .reset(reset), .bclk(bclk), .lrclk(lrclk), .sample(sample_out),
                 .sdata(sdata), .sample_tick(sample_tick));

    // ------------------------------------------------------------ codec setup
    wire codec_ok, codec_err;
    codec_init #(.POWERUP_CYCLES(POWERUP_CYCLES), .CLOCK_CYCLES(CLOCK_CYCLES), .QUARTER(I2C_QUARTER)) ci (
        .clk(clk), .reset(reset), .done(codec_ok), .error(codec_err),
        .scl_o(scl_o), .sda_o(sda_o), .sda_i(sda_i));

    // ------------------------------------------------------------ display status
    reg [17:0] prev_notes;                    // last three notes started
    always @(posedge clk) begin
        if (reset | lm_clear) prev_notes <= 18'd0;
        else if (note_on)     prev_notes <= {prev_notes[11:0], on_note};
    end

    localparam SW = 2+1+1+2+1+2+18+18+3+6+1+6+1+7+1+1;    // 71
    wire [SW-1:0] st_sys = {mode, paused, jam_armed, temp_level, sw_s[0], song,
                            prev_notes, notes, gate, next_note, next_valid,
                            lm_note, lm_valid, hits, codec_ok, codec_err};
    wire [SW-1:0] st_pix;
    sync_bus #(.W(SW)) sb (.clk(pclk), .d(st_sys), .q(st_pix));

    wire [1:0]  p_mode, p_temp, p_song;
    wire        p_paused, p_armed, p_echo, p_nv, p_av, p_ok, p_err;
    wire [17:0] p_prev, p_now;
    wire [2:0]  p_gate;
    wire [5:0]  p_next, p_ai;
    wire [6:0]  p_hits;
    assign {p_mode, p_paused, p_armed, p_temp, p_echo, p_song, p_prev, p_now, p_gate,
            p_next, p_nv, p_ai, p_av, p_hits, p_ok, p_err} = st_pix;

    wire [9:0] scope_addr;
    wire signed [7:0] scope_data;
    scope_buffer scope (.wclk(clk), .reset(reset), .we(st6), .sample(sample_out),
                        .rclk(pclk), .raddr(scope_addr), .rdata(scope_data));

    video_out #(.MEM_DIR(MEM_DIR)) vid (
        .pclk(pclk), .reset(preset),
        .mode(p_mode), .paused(p_paused), .armed(p_armed), .temp(p_temp), .echo_on(p_echo),
        .song(p_song), .prev_notes(p_prev), .now_notes(p_now), .now_gate(p_gate),
        .next_note(p_next), .next_valid(p_nv), .ai_note(p_ai), .ai_valid(p_av),
        .hits(p_hits), .codec_ok(p_ok), .codec_err(p_err),
        .scope_addr(scope_addr), .scope_data(scope_data),
        .tmds_b(tmds_b), .tmds_g(tmds_g), .tmds_r(tmds_r));

    // ------------------------------------------------------------ LEDs
    // led0 playing a song, led1 AI jamming, led2 jam armed, led3 codec ready.
    // RGB0 shows the temperature (blue 0.0, green 0.6, yellow 0.9, red 1.3),
    // RGB1 flashes white on each AI note and is red on a codec error.
    // RGB LEDs are dimmed to 1/16.
    reg [3:0]  dim;
    reg [22:0] flash;
    always @(posedge clk) begin
        dim <= reset ? 4'd0 : dim + 4'd1;
        if (reset)                   flash <= 23'd0;
        else if (note_on && in_jam)  flash <= 23'd5000000;          // 50 ms
        else if (flash != 0)         flash <= flash - 23'd1;
    end
    wire on = (dim == 4'd0);
    assign led  = {codec_ok, jam_armed, mode == 2'd2, mode == 2'd1};
    assign rgb0 = !on ? 3'b000 :
                  (temp_level == 2'd0) ? 3'b001 : (temp_level == 2'd1) ? 3'b010 :
                  (temp_level == 2'd2) ? 3'b110 : 3'b100;
    assign rgb1 = !on ? 3'b000 : codec_err ? 3'b100 : (flash != 0) ? 3'b111 : 3'b000;

endmodule
