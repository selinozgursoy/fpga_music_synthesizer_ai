# fpga-ai-jam: simulation and model pipeline
#   make tables   regenerate font / wavetable / song ROM tables (tools/gen_tables.py)
#   make train    train + quantize the model, export weights and test vectors
#   make test     run every testbench with Icarus Verilog
#   make tb_<name>  run one testbench

IVERILOG ?= iverilog -g2005 -Wall -Wno-timescale -Wno-implicit-dimensions
VVP      ?= vvp -n
B        := build

MUSIC := rtl/music/song_rom.v rtl/music/tick_gen.v rtl/music/mode_ctrl.v \
         rtl/music/sequencer.v rtl/music/voice.v rtl/music/voices.v rtl/music/audio_fx.v
ML    := rtl/ml/note_lm.v
PLAT  := rtl/platform/debounce.v rtl/platform/i2c_master.v rtl/platform/codec_init.v \
         rtl/platform/i2s_out.v rtl/platform/sync_bus.v
VIDEO := rtl/video/video_timing.v rtl/video/tmds_encoder.v rtl/video/screen_text.v \
         rtl/video/scope_buffer.v rtl/video/video_out.v
CORE  := rtl/top/jam_core.v $(MUSIC) $(ML) $(PLAT) $(VIDEO)

TBS := tb_note_lm tb_sequencer tb_voice tb_audio_fx tb_tick_mode tb_debounce \
       tb_codec tb_i2s_out tb_tmds_encoder tb_video tb_jam_core

tb_note_lm_SRC      := $(ML)
tb_sequencer_SRC    := rtl/music/mode_ctrl.v rtl/music/song_rom.v rtl/music/sequencer.v $(ML)
tb_voice_SRC        := rtl/music/voice.v rtl/music/voices.v
tb_audio_fx_SRC     := rtl/music/audio_fx.v
tb_tick_mode_SRC    := rtl/music/tick_gen.v rtl/music/mode_ctrl.v
tb_debounce_SRC     := rtl/platform/debounce.v
tb_codec_SRC        := rtl/platform/i2c_master.v rtl/platform/codec_init.v sim/models/i2c_slave_model.v
tb_i2s_out_SRC      := rtl/platform/i2s_out.v sim/models/codec_clock_model.v
tb_tmds_encoder_SRC := rtl/video/tmds_encoder.v
tb_video_SRC        := rtl/video/video_timing.v rtl/video/screen_text.v rtl/video/scope_buffer.v \
                       rtl/video/video_out.v rtl/video/tmds_encoder.v
tb_jam_core_SRC     := $(CORE) sim/models/i2c_slave_model.v sim/models/codec_clock_model.v

.PHONY: test tables train clean $(TBS)

test: $(TBS)
	@echo "---- summary ----"
	@cat $(B)/*.log | grep -E "^(PASS|FAIL)" | sort | uniq

$(TBS):
	@mkdir -p $(B)
	@$(IVERILOG) -o $(B)/$@ sim/tb/$@.v $($@_SRC)
	@if [ $@ = tb_sequencer ]; then \
	    for c in twinkle_t2 ode_t3 cold_t1; do $(VVP) $(B)/$@ +case=$$c; done; \
	 else $(VVP) $(B)/$@; fi 2>&1 | grep -v "^VCD\|finish called\|readmem" | tee $(B)/$@.log

tables:
	python3 tools/gen_tables.py

train:
	python3 ml/train.py

clean:
	rm -rf $(B)
