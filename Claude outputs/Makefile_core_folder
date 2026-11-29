# ==== THIS FILE GOES TO: verilog/core/Makefile  (replace the existing one) ====
#      Windows: D:\GitHub\GSL\verilog\core\Makefile
# core -- gsl_core: fe_cond + hb_dec2 + s1fe at 50 kHz (Stage-1 events) + evt_sched + gcc_engine (Stage-2 TDOAs)
#   make WAVS="a.wav b.wav"   prepare -> build -> simulate every recording -> check
#   make prepare              recordings -> 100 kHz s16 stimuli, processor jobs, core_cfg.txt
#   make sim                  simulate every recording in core_list.txt
#   make check                bit-exact check vs core_model.py + TDOA vs gs_det_tdoa.xcorr_tdoa
#   make FRAME_DIV=1000       real-time cadence (default 700: s1fe needs ~620 cycles per frame)
#   make clean
# Default recordings: Cipatat development cuts (51.2 kHz, resampled to 100 kHz), first 3 s.
# Needs Python 3 (numpy, scipy; numba recommended for s1fe_model) and Verilator 5.

PY        ?= python3
FRAME_DIV ?= 700
CIP       := ../../sound/Cipatat_ori
WAVS      ?= $(CIP)/rec-m16_audio_4ch_cut.wav $(CIP)/rec-minimi_audio_4ch_cut.wav \
             $(CIP)/rec-ak47-2_audio_4ch_cut.wav $(CIP)/rec-ak47-3_audio_4ch_cut.wav
T0        ?= 0
DUR       ?= 3
FR := ../frontend
DE := ../detect
CO := ../corr

RTL = gsl_core.v evt_sched.v \
      $(FR)/replay_src.v $(FR)/timebase.v $(FR)/fe_cond.v $(FR)/mb_decim.v $(FR)/cap_ring.v $(FR)/hb_dec2.v \
      $(DE)/s1fe_top.v $(DE)/s1_stream.v $(DE)/s1_cand.v $(DE)/s1_feat.v $(DE)/s1_tail.v \
      $(CO)/fft_sdp_ram.v $(CO)/fft_buf_bank.v $(CO)/fft2048_twiddle_rom.v $(CO)/fft2048_bfly.v \
      $(CO)/fft2048.v $(CO)/xspec_unit.v $(CO)/xspec.v $(CO)/gcc_loader.v $(CO)/peak_search.v \
      $(CO)/gcc_engine.v

all: prepare sim check

# ROMs next to the simulation (the RTL opens them by name)
roms:
	cd $(FR) && $(PY) gen_stream_coef.py
	$(MAKE) -C $(CO) roms
	cd $(DE) && $(PY) gen_s1fe.py && cp s1fe_cfg_50k.vh s1fe_cfg.vh
	cp $(FR)/fe_fdelay.hex $(FR)/decim63.hex $(CO)/tw2048_re.hex $(CO)/tw2048_im.hex \
	   $(CO)/rsqrt1024.hex $(CO)/xcw_100k.hex $(CO)/taper256.hex \
	   $(DE)/s1fe_bq_50k.hex $(DE)/s1fe_ap.hex $(DE)/s1fe_log.hex $(DE)/s1fe_exp.hex .

prepare: roms
	$(PY) core_check.py prepare $(WAVS) --t0 $(T0) --dur $(DUR)

obj_dir/Vtb_gsl_core: $(RTL) tb_gsl_core.v
	verilator --binary --timing -O3 -j 2 --x-assign fast --x-initial fast -Wno-fatal -Wno-lint \
	    -Wno-style -Wno-WIDTH -Wno-INITIALDLY -GFRAME_DIV=$(FRAME_DIV) -I$(DE) \
	    --top-module tb_gsl_core -o Vtb_gsl_core tb_gsl_core.v $(RTL)

sim: obj_dir/Vtb_gsl_core
	@while read n f; do \
	  echo "--- $$n ---"; \
	  ./obj_dir/Vtb_gsl_core +stim=core_$$n.hex +nframes=$$f +cfg=core_cfg.txt \
	      +hj=core_$${n}_hj.txt +out=core_$$n; \
	done < core_list.txt

check:
	$(PY) core_check.py check

clean:
	rm -rf obj_dir core_*.hex core_*_hj.txt core_*_x.txt core_*_y.txt core_*_ev.txt \
	       core_cfg.txt core_list.txt *.hex __pycache__

.PHONY: all roms prepare sim check clean
