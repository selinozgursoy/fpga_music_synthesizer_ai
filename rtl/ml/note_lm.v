// note_lm: a tiny int8 "language model" over note events.
//
// After every note event (note, wait code, dur code) it predicts the next
// event: the next note (as an interval from this one), the next wait and the
// next duration. With temperature 0 the prediction is the argmax and is
// graded against the song (hit counter for the display). In jam mode the
// sequencer plays the prediction and feeds it back, with Gumbel-max sampling
// at the chosen temperature so the music doesn't loop.
//
// Model (weights in mem/lm_*.mem from ml/train.py; ml/lm.py is the bit-exact
// reference):
//   tokens: 8 x (interval class 0..25, wait code 0..12, dur code 0..8)
//   acc1[j] = b1[j] + sum_t E_iv[t][iv_t][j] + E_w[t][w_t][j] + E_d[t][d_t][j]
//   h[j]    = min(max(acc1[j], 0) >> sh1, 127)                 j = 0..31
//   z[k]    = b2[k] + sum_j W2[k][j] * h[j]                    k = 0..45
//   s[k]    = z[k] + ((G[r_k] * tmul[temp]) >>> 8)             r_k from xorshift32
//   heads: interval k = 0..25, wait k = 26..37, duration k = 38..45; each
//   picks the first largest s[k] among allowed classes.
//
// Timing: layer 1 reads three embedding ROMs in parallel, 256 cycles; layer 2
// is one 8x8 MAC per cycle, 46 x 32 = 1472 cycles. About 1.75k cycles per
// event (17.5 us at 100 MHz). Events queue in an 8-entry FIFO.

module note_lm #(
    parameter MEM_DIR = ""                  // prefix for the .mem files
) (
    input             clk,
    input             reset,

    input             ev_valid,             // 1-cycle pulse: a note was played
    input      [5:0]  ev_note,              // 1..63
    input      [3:0]  ev_wait,              // wait code
    input      [3:0]  ev_dur,               // duration code
    input             ev_grade,             // grade the current prediction
    input      [1:0]  ev_temp,              // temperature level for the next prediction

    input             reseed,               // load the RNG (only while idle)
    input      [31:0] seed,

    output reg [5:0]  pred_note,
    output reg [3:0]  pred_wait,
    output reg [3:0]  pred_dur,
    output reg        pred_valid,
    output reg [6:0]  hits,                 // hits in the last 100 graded predictions
    output reg        done,                 // 1-cycle pulse: prediction updated
    output            busy
);

    // ---------------------------------------------------------------
    // ROMs
    // ---------------------------------------------------------------
    reg [7:0]  emb_iv [0:8191];   // {t, iv[4:0], j}
    reg [7:0]  emb_w  [0:4095];   // {t, w[3:0],  j}
    reg [7:0]  emb_d  [0:4095];   // {t, d[3:0],  j}
    reg [15:0] b1_rom [0:31];
    reg [7:0]  w2_rom [0:2047];   // {k[5:0], j}
    reg [23:0] b2_rom [0:63];
    reg [15:0] cfg    [0:7];      // [0] sh1, [1..4] tmul per temperature
    reg [11:0] gumbel [0:255];

    initial begin
        $readmemh({MEM_DIR, "lm_emb_iv.mem"}, emb_iv);
        $readmemh({MEM_DIR, "lm_emb_w.mem"},  emb_w);
        $readmemh({MEM_DIR, "lm_emb_d.mem"},  emb_d);
        $readmemh({MEM_DIR, "lm_b1.mem"},     b1_rom);
        $readmemh({MEM_DIR, "lm_w2.mem"},     w2_rom);
        $readmemh({MEM_DIR, "lm_b2.mem"},     b2_rom);
        $readmemh({MEM_DIR, "lm_cfg.mem"},    cfg);
        $readmemh({MEM_DIR, "gumbel.mem"},    gumbel);
    end

    wire [4:0] sh1 = cfg[0][4:0];

    localparam S_IDLE = 2'd0, S_L1 = 2'd1, S_L2 = 2'd2, S_WAIT = 2'd3;
    reg [1:0] state;

    // ---------------------------------------------------------------
    // Event FIFO: {temp, grade, note, wait, dur}
    // ---------------------------------------------------------------
    reg [16:0] fifo [0:7];
    reg [2:0]  wr_ptr, rd_ptr;
    reg [3:0]  fifo_count;

    wire fifo_empty = (fifo_count == 4'd0);
    wire push = ev_valid && (fifo_count != 4'd8);
    wire pop  = (state == S_IDLE) && !fifo_empty;

    always @(posedge clk) begin
        if (push)
            fifo[wr_ptr] <= {ev_temp, ev_grade, ev_note, ev_wait, ev_dur};
        if (reset) begin
            wr_ptr <= 3'd0;
            rd_ptr <= 3'd0;
            fifo_count <= 4'd0;
        end else begin
            if (push) wr_ptr <= wr_ptr + 3'd1;
            if (pop)  rd_ptr <= rd_ptr + 3'd1;
            fifo_count <= fifo_count + {3'd0, push} - {3'd0, pop};
        end
    end

    wire [16:0] head   = fifo[rd_ptr];
    wire [1:0]  h_temp = head[16:15];
    wire        h_grade = head[14];
    wire [5:0]  h_note = head[13:8];
    wire [3:0]  h_wait = head[7:4];
    wire [3:0]  h_dur  = head[3:0];

    assign busy = (state != S_IDLE) || !fifo_empty;

    // ---------------------------------------------------------------
    // Token history and the new interval token
    // ---------------------------------------------------------------
    reg [5:0] last_note;
    reg [4:0] tiv [0:7];
    reg [3:0] tw  [0:7];
    reg [3:0] td  [0:7];

    wire [6:0] up       = {1'b0, h_note} + 7'd12;
    wire [6:0] last_ext = {1'b0, last_note};
    wire       in_range = (up >= last_ext) && (up <= last_ext + 7'd24);
    wire [6:0] cls      = up - last_ext;
    wire [4:0] new_iv   = (last_note == 6'd0 || !in_range) ? 5'd25 : cls[4:0];

    wire hit = (pred_note == h_note);
    reg [99:0] win;

    // ---------------------------------------------------------------
    // RNG: xorshift32
    // ---------------------------------------------------------------
    reg  [31:0] rng;
    wire [31:0] x1 = rng ^ (rng << 13);
    wire [31:0] x2 = x1 ^ (x1 >> 17);
    wire [31:0] rng_next = x2 ^ (x2 << 5);
    wire [31:0] seed_mix = seed ^ 32'h2545F491;

    // ---------------------------------------------------------------
    // Issue counters and ROM read ports
    // ---------------------------------------------------------------
    reg  [7:0]  c1;                         // {j, t}
    reg  [10:0] c2;                         // {k, j}
    wire [2:0]  c1_t = c1[2:0];
    wire [4:0]  c1_j = c1[7:3];

    reg [7:0] eiv_q, ew_q, ed_q, w2_q;
    always @(posedge clk) begin
        eiv_q <= emb_iv[{c1_t, tiv[c1_t], c1_j}];
        ew_q  <= emb_w [{c1_t, tw[c1_t],  c1_j}];
        ed_q  <= emb_d [{c1_t, td[c1_t],  c1_j}];
        w2_q  <= w2_rom[c2];
    end

    // ---------------------------------------------------------------
    // Layer 1 accumulate (p1 stage)
    // ---------------------------------------------------------------
    reg        p1_v, p1_first, p1_last;
    reg  [4:0] p1_j;
    reg signed [19:0] acc1;
    reg  [6:0] h_mem [0:31];

    wire [15:0]        b1_word   = b1_rom[p1_j];
    wire signed [19:0] b1_ext    = {{4{b1_word[15]}}, b1_word};
    wire signed [19:0] eiv_ext   = {{12{eiv_q[7]}}, eiv_q};
    wire signed [19:0] ew_ext    = {{12{ew_q[7]}},  ew_q};
    wire signed [19:0] ed_ext    = {{12{ed_q[7]}},  ed_q};
    wire signed [19:0] acc1_next = (p1_first ? b1_ext : acc1) + eiv_ext + ew_ext + ed_ext;
    wire        [19:0] acc1_sh   = acc1_next >> sh1;
    wire        [6:0]  h_new     = acc1_next[19]    ? 7'd0   :
                                   (|acc1_sh[19:7])  ? 7'd127 : acc1_sh[6:0];

    // ---------------------------------------------------------------
    // Layer 2: multiply (q1 -> q2), accumulate + sample + argmax (q2)
    // ---------------------------------------------------------------
    reg        q1_v, q1_first, q1_last;
    reg  [5:0] q1_k;
    reg  [4:0] q1_j;
    reg        q2_v, q2_first, q2_last;
    reg  [5:0] q2_k;
    reg signed [15:0] prod;
    reg signed [25:0] acc2;

    wire signed [7:0]  w2_s      = w2_q;
    wire signed [7:0]  h_s       = {1'b0, h_mem[q1_j]};
    wire [23:0]        b2_word   = b2_rom[q2_k];
    wire signed [25:0] b2_ext    = {{2{b2_word[23]}}, b2_word};
    wire signed [25:0] prod_ext  = {{10{prod[15]}}, prod};
    wire signed [25:0] acc2_next = (q2_first ? b2_ext : acc2) + prod_ext;

    // Gumbel noise for the class in the q2 stage, ready 3 cycles after q2_first
    reg  [7:0]  r_q;
    reg  [11:0] g_q;
    reg  [15:0] tmul;
    reg signed [20:0] noise;
    wire signed [11:0] g_s     = g_q;
    wire signed [16:0] tmul_s  = {1'b0, tmul};
    wire signed [28:0] nprod   = g_s * tmul_s;

    wire signed [27:0] score = {{2{acc2_next[25]}}, acc2_next} + {{7{noise[20]}}, noise};

    // Heads and masks
    wire in_iv = (q2_k < 6'd26);
    wire in_w  = (q2_k >= 6'd26) && (q2_k < 6'd38);
    wire [6:0] iv_sum   = {1'b0, last_note} + {1'b0, q2_k};       // last + k
    wire iv_ok          = (q2_k != 6'd25) && (iv_sum >= 7'd13) && (iv_sum <= 7'd75);
    wire chord_full     = (tw[0] == 4'd0) && (tw[1] == 4'd0);
    wire w_ok           = !(q2_k == 6'd26 && chord_full);

    reg signed [27:0] best_iv, best_w, best_d;
    reg [4:0] k_iv;
    reg [3:0] k_w, k_d;
    reg has_iv, has_w, has_d;
    reg fin;

    // Prediction from the winners
    wire [6:0] pn = {1'b0, last_note} + {2'b0, k_iv} - 7'd12;

    // ---------------------------------------------------------------
    // Control and datapath
    // ---------------------------------------------------------------
    integer i;
    always @(posedge clk) begin
        if (reset) begin
            state      <= S_IDLE;
            c1         <= 8'd0;
            c2         <= 11'd0;
            p1_v       <= 1'b0;
            q1_v       <= 1'b0;
            q2_v       <= 1'b0;
            fin        <= 1'b0;
            done       <= 1'b0;
            last_note  <= 6'd0;
            for (i = 0; i < 8; i = i + 1) begin
                tiv[i] <= 5'd25;
                tw[i]  <= 4'd12;
                td[i]  <= 4'd8;
            end
            pred_note  <= 6'd0;
            pred_wait  <= 4'd0;
            pred_dur   <= 4'd0;
            pred_valid <= 1'b0;
            win        <= 100'd0;
            hits       <= 7'd0;
            rng        <= 32'h2545F491;      // seed_state(0)
            tmul       <= 16'd0;
        end else begin
            p1_v <= 1'b0;
            q1_v <= 1'b0;
            fin  <= 1'b0;
            done <= 1'b0;

            case (state)
                S_IDLE: if (!fifo_empty) begin
                    if (h_grade && pred_valid) begin
                        win  <= {win[98:0], hit};
                        hits <= hits + {6'd0, hit} - {6'd0, win[99]};
                    end
                    for (i = 7; i > 0; i = i - 1) begin
                        tiv[i] <= tiv[i-1];
                        tw[i]  <= tw[i-1];
                        td[i]  <= td[i-1];
                    end
                    tiv[0]    <= new_iv;
                    tw[0]     <= h_wait;
                    td[0]     <= h_dur;
                    last_note <= h_note;
                    tmul      <= cfg[{1'b0, h_temp} + 3'd1];
                    has_iv    <= 1'b0;
                    has_w     <= 1'b0;
                    has_d     <= 1'b0;
                    c1        <= 8'd0;
                    state     <= S_L1;
                end else if (reseed) begin
                    rng <= (seed_mix == 32'd0) ? 32'd1 : seed_mix;
                end

                S_L1: begin
                    p1_v     <= 1'b1;
                    p1_first <= (c1_t == 3'd0);
                    p1_last  <= (c1_t == 3'd7);
                    p1_j     <= c1_j;
                    c1       <= c1 + 8'd1;
                    if (c1 == 8'd255) begin
                        c2    <= 11'd0;
                        state <= S_L2;
                    end
                end

                S_L2: begin
                    q1_v     <= 1'b1;
                    q1_first <= (c2[4:0] == 5'd0);
                    q1_last  <= (c2[4:0] == 5'd31);
                    q1_k     <= c2[10:5];
                    q1_j     <= c2[4:0];
                    c2       <= c2 + 11'd1;
                    if (c2 == 11'd1471)               // 46 x 32 - 1
                        state <= S_WAIT;
                end

                S_WAIT: if (fin) begin
                    pred_note  <= pn[5:0];
                    pred_wait  <= k_w;
                    pred_dur   <= k_d;
                    pred_valid <= 1'b1;
                    done       <= 1'b1;
                    state      <= S_IDLE;
                end
            endcase

            // layer 1
            if (p1_v) begin
                acc1 <= acc1_next;
                if (p1_last)
                    h_mem[p1_j] <= h_new;
            end

            // layer 2 multiply
            q2_v     <= q1_v;
            q2_first <= q1_first;
            q2_last  <= q1_last;
            q2_k     <= q1_k;
            if (q1_v)
                prod <= w2_s * h_s;

            // noise pipeline: one RNG step per class, started at q2_first
            if (q2_v && q2_first) begin
                rng <= rng_next;
                r_q <= rng_next[7:0];
            end
            g_q   <= gumbel[r_q];
            noise <= nprod >>> 8;

            // layer 2 accumulate, sample, per-head argmax
            if (q2_v) begin
                acc2 <= acc2_next;
                if (q2_last) begin
                    if (in_iv) begin
                        if (iv_ok && (!has_iv || score > best_iv)) begin
                            best_iv <= score;
                            k_iv    <= q2_k[4:0];
                            has_iv  <= 1'b1;
                        end
                    end else if (in_w) begin
                        if (w_ok && (!has_w || score > best_w)) begin
                            best_w <= score;
                            k_w    <= q2_k[3:0] - 4'd10;      // k - 26 (mod 16)
                            has_w  <= 1'b1;
                        end
                    end else begin
                        if (!has_d || score > best_d) begin
                            best_d <= score;
                            k_d    <= q2_k[3:0] - 4'd6;       // k - 38 (mod 16)
                            has_d  <= 1'b1;
                        end
                    end
                    if (q2_k == 6'd45)
                        fin <= 1'b1;
                end
            end
        end
    end

endmodule
