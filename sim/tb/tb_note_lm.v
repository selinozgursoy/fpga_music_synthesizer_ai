`timescale 1ns / 1ps
// Bit-exact check of note_lm against ml/lm.py (vectors from ml/vectors.py).
// Line format (hex): cmd note wait dur grade temp seed  valid note wait dur hits
//   cmd 0 = event + wait idle + check, 1 = event (burst, no wait),
//       2 = reset, 3 = reseed

module tb_note_lm;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg        reset = 1'b1;
    reg        ev_valid = 1'b0;
    reg [5:0]  ev_note = 0;
    reg [3:0]  ev_wait = 0, ev_dur = 0;
    reg        ev_grade = 0;
    reg [1:0]  ev_temp = 0;
    reg        reseed = 1'b0;
    reg [31:0] seed = 0;

    wire [5:0] pred_note;
    wire [3:0] pred_wait, pred_dur;
    wire       pred_valid, done, busy;
    wire [6:0] hits;

    note_lm #(.MEM_DIR("mem/")) dut (
        .clk(clk), .reset(reset),
        .ev_valid(ev_valid), .ev_note(ev_note), .ev_wait(ev_wait), .ev_dur(ev_dur),
        .ev_grade(ev_grade), .ev_temp(ev_temp),
        .reseed(reseed), .seed(seed),
        .pred_note(pred_note), .pred_wait(pred_wait), .pred_dur(pred_dur),
        .pred_valid(pred_valid), .hits(hits), .done(done), .busy(busy)
    );

    integer fd, rc, line, checks, errors, cycles, maxc;
    reg [31:0] cmd, n, w, d, g, t, s, ev_, en, ew, ed, eh;

    initial begin
        fd = $fopen("sim/vectors/lm_vectors.txt", "r");
        if (fd == 0) begin
            $display("FAIL: cannot open sim/vectors/lm_vectors.txt");
            $finish;
        end
        checks = 0; errors = 0; line = 0; maxc = 0;
        repeat (3) @(negedge clk);
        reset = 1'b0;

        while (!$feof(fd)) begin
            rc = $fscanf(fd, "%h %h %h %h %h %h %h %h %h %h %h %h\n",
                         cmd, n, w, d, g, t, s, ev_, en, ew, ed, eh);
            if (rc == 12) begin
                line = line + 1;
                if (cmd == 2) begin
                    @(negedge clk) reset = 1'b1;
                    @(negedge clk) reset = 1'b0;
                end else if (cmd == 3) begin
                    @(negedge clk) begin reseed = 1'b1; seed = s; end
                    @(negedge clk) reseed = 1'b0;
                end else begin
                    @(negedge clk) begin
                        ev_valid = 1'b1; ev_note = n; ev_wait = w; ev_dur = d;
                        ev_grade = g; ev_temp = t;
                    end
                    @(negedge clk) ev_valid = 1'b0;
                    if (cmd == 0) begin
                        cycles = 0;
                        while (busy) begin
                            @(negedge clk);
                            cycles = cycles + 1;
                            if (cycles > 50000) begin
                                $display("FAIL: stuck busy at line %0d", line);
                                $finish;
                            end
                        end
                        if (cycles > maxc) maxc = cycles;
                        checks = checks + 1;
                        if (pred_valid !== ev_[0] || pred_note !== en[5:0] ||
                            pred_wait !== ew[3:0] || pred_dur !== ed[3:0] || hits !== eh[6:0]) begin
                            errors = errors + 1;
                            if (errors <= 10)
                                $display("MISMATCH line %0d: got v%b n%0d w%0d d%0d hits%0d, want v%0d n%0d w%0d d%0d hits%0d",
                                         line, pred_valid, pred_note, pred_wait, pred_dur, hits,
                                         ev_, en, ew, ed, eh);
                        end
                    end else begin
                        @(negedge clk);
                    end
                end
            end
        end
        $fclose(fd);
        $display("tb_note_lm: %0d lines, %0d checked, %0d errors, longest wait %0d cycles",
                 line, checks, errors, maxc);
        if (errors == 0 && checks > 0) $display("PASS tb_note_lm");
        else                           $display("FAIL tb_note_lm");
        $finish;
    end

endmodule
