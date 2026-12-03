# ==== THIS FILE GOES TO: verilog/sim/Makefile  (new file) ====
#      Windows: D:\GitHub\GSL\verilog\sim\Makefile
# verilog/sim -- every simulation of the detector RTL (../rtl) against its bit-true models (../model)
#
#   make roms                  regenerate the ROMs (../rom) and det_cfg_<fs>.vh (../rtl); copy the ROMs here
#   make fft                   fft_2048 unit test (Icarus) vs fft_model.py
#   make xc                    correlation engine (Verilator): synthetic jobs, bit-exact + accuracy
#   make det WAV=<file.wav>    Stage-1 classifier (det_top) vs det_model.py, one recording
#   make det-all               det_top vs det_model.py on the Cipatat development cuts
#   make det-compare           det_model.py events vs python/gs_det_events.py (Stage 1)
#   make core                  gsl_core: prepare -> simulate -> check (WAVS="a.wav b.wav", T0, DUR)
#   make core-compare          gsl_core events through detect_shots vs the Python detector
#   make soc                   gsl_mm (registers, mailbox, replay DMA) vs the core run (run `make core` first)
#   make all                   fft xc core soc
#   make clean
#   FRAME_DIV=1000             real-time cadence for core / soc / det (default 700: det needs ~620 cycles per frame)
#
# The RTL opens its ROMs by file name ($readmemh), so they are copied into this folder.
# Needs Python 3 (numpy, scipy; numba recommended), Verilator 5 and Icarus Verilog.

PY        ?= python3
SIM       ?= verilator
FRAME_DIV ?= 700
RTLD      := ../rtl
CIP       := ../../sound/Cipatat_ori
DEV       := $(CIP)/rec-m16_audio_4ch_cut.wav $(CIP)/rec-ak47_audio_4ch_cut.wav $(CIP)/rec-dragunov_audio_4ch_cut.wav \
             $(CIP)/rec-minimi_audio_4ch_cut.wav $(CIP)/rec-ax338_audio_4ch_cut.wav $(CIP)/rec-steyr_audio_4ch_cut.wav \
             $(CIP)/rec-ak47-2_audio_4ch_cut.wav $(CIP)/rec-m16-2_audio_4ch_cut.wav $(CIP)/rec-ak47-3_audio_4ch_cut.wav
WAV       ?= $(CIP)/rec-m16_audio_4ch_cut.wav
WAVS      ?= $(CIP)/rec-m16_audio_4ch_cut.wav $(CIP)/rec-minimi_audio_4ch_cut.wav \
             $(CIP)/rec-ak47-2_audio_4ch_cut.wav $(CIP)/rec-ak47-3_audio_4ch_cut.wav
T0        ?= 0
DUR       ?= 3

FFT_RTL  = $(addprefix $(RTLD)/, fft_sdp_ram.v fft_buf_bank.v fft_twiddle_rom.v fft_bfly.v fft_2048.v)
XC_RTL   = $(FFT_RTL) $(addprefix $(RTLD)/, xc_xspec_unit.v xc_xspec.v xc_loader.v xc_peak.v xc_engine.v)
DET_RTL  = $(addprefix $(RTLD)/, det_top.v det_stream.v det_cand.v det_feat.v sw_tail.v)
CORE_RTL = $(addprefix $(RTLD)/, gsl_core.v evt_sched.v replay_src.v timebase.v filt_cond.v filt_mb_dec5.v \
             ring_cap.v filt_hb_dec2.v) $(DET_RTL) $(XC_RTL)
SOC_RTL  = $(addprefix $(RTLD)/, gsl_mm.v gsl_mbox.v replay_dma.v) $(CORE_RTL)

VFLAGS = --binary --timing -O3 -j 2 --x-assign fast --x-initial fast -Wno-fatal -Wno-lint -Wno-style \
         -Wno-WIDTH -Wno-INITIALDLY -I$(RTLD)

all: fft xc core soc

# ---------------- ROMs ----------------
roms:
	$(PY) ../model/gen_filt_coef.py
	$(PY) ../model/gen_fft_twiddle.py
	$(PY) ../model/gen_xc_rsqrt.py
	$(PY) ../model/gen_xc_rom.py --fs 100000
	$(PY) ../model/gen_det.py
	cp $(RTLD)/det_cfg_50k.vh $(RTLD)/det_cfg.vh
	cp ../rom/*.hex .

romcopy:
	cp ../rom/*.hex .

# ---------------- fft_2048 (Icarus) ----------------
fft: romcopy
	iverilog -g2005 -o tb_fft.vvp tb_fft.v $(FFT_RTL)
	vvp -n tb_fft.vvp
	$(PY) ../model/fft_model.py check tb_vec_*.txt

# ---------------- correlation engine ----------------
obj_xc/Vtb_xc_engine: $(XC_RTL) $(RTLD)/ring_cap.v tb_xc_engine.v
	verilator --binary --timing -O3 -Wno-fatal -Wno-lint -Wno-style --Mdir obj_xc \
	    --top-module tb_xc_engine -o Vtb_xc_engine tb_xc_engine.v $(XC_RTL) $(RTLD)/ring_cap.v

xc: romcopy obj_xc/Vtb_xc_engine
	$(PY) xc_check.py prepare
	./obj_xc/Vtb_xc_engine
	$(PY) xc_check.py check

# ---------------- Stage-1 classifier ----------------
det:
	$(PY) det_check.py $(WAV) --sim $(SIM) --frame-div $(FRAME_DIV)

det-all:
	@for f in $(DEV); do $(PY) det_check.py $$f --sim $(SIM) --frame-div $(FRAME_DIV) | tail -1; done

det-compare:
	$(PY) det_cmp_python.py $(DEV)

# ---------------- gsl_core ----------------
core-prepare: romcopy
	$(PY) core_check.py prepare $(WAVS) --t0 $(T0) --dur $(DUR)

obj_core/Vtb_gsl_core: $(CORE_RTL) tb_gsl_core.v
	verilator $(VFLAGS) -GFRAME_DIV=$(FRAME_DIV) --Mdir obj_core \
	    --top-module tb_gsl_core -o Vtb_gsl_core tb_gsl_core.v $(CORE_RTL)

core-sim: obj_core/Vtb_gsl_core
	@while read n f; do \
	  echo "--- $$n ---"; \
	  ./obj_core/Vtb_gsl_core +stim=core_$$n.hex +nframes=$$f +cfg=core_cfg.txt \
	      +hj=core_$${n}_hj.txt +out=core_$$n; \
	done < core_list.txt

core-check:
	$(PY) core_check.py check

core: core-prepare core-sim core-check

core-compare:
	$(PY) core_cmp_python.py $(DEV)

# ---------------- gsl_mm ----------------
obj_soc/Vtb_gsl_mm: $(SOC_RTL) tb_gsl_mm.v
	verilator $(VFLAGS) -GFRAME_DIV=$(FRAME_DIV) --Mdir obj_soc \
	    --top-module tb_gsl_mm -o Vtb_gsl_mm tb_gsl_mm.v $(SOC_RTL)

soc: romcopy obj_soc/Vtb_gsl_mm
	$(PY) soc_check.py

clean:
	rm -rf obj_xc obj_core obj_soc work tb_fft.vvp tb_vec_*.txt cj_jobs.txt cj_ring_*.hex cj_out_*.txt cj_prep.json \
	       core_*.hex core_*_hj.txt core_*_x.txt core_*_y.txt core_*_ev.txt core_cfg.txt core_list.txt \
	       soc_*_x.txt soc_*_y.txt soc_*_ev.txt soc_raw.txt soc_ovf* *.hex __pycache__ ../model/__pycache__

.PHONY: all roms romcopy fft xc det det-all det-compare core-prepare core-sim core-check core core-compare soc clean
