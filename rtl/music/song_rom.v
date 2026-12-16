// song_rom: the four songs (mem/song_rom.mem, built by tools/gen_tables.py),
// plus per-song start address, tempo and title.
//
// Entry: [15:10] note, [9:6] wait code, [5:2] duration code; 0 = end of song.

module song_rom #(
    parameter MEM_DIR = ""
) (
    input             clk,
    input      [9:0]  addr,
    output reg [15:0] data,              // 1-cycle latency
    input      [1:0]  song,
    output     [9:0]  start_addr,
    output     [15:0] samples_per_tick,
    input      [5:0]  name_idx,          // {song, char[3:0]}
    output     [7:0]  name_char
);
    reg [15:0] rom  [0:1023];
    reg [25:0] meta [0:3];
    reg [7:0]  name [0:63];

    initial begin
        $readmemh({MEM_DIR, "song_rom.mem"},  rom);
        $readmemh({MEM_DIR, "song_meta.mem"}, meta);
        $readmemh({MEM_DIR, "song_name.mem"}, name);
    end

    always @(posedge clk)
        data <= rom[addr];

    assign start_addr       = meta[song][25:16];
    assign samples_per_tick = meta[song][15:0];
    assign name_char        = name[name_idx];

endmodule
