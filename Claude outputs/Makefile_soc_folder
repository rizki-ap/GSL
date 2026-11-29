# ==== THIS FILE GOES TO: verilog/soc/Makefile  (replace the existing one) ====
#      Windows: D:\GitHub\GSL\verilog\soc\Makefile
# soc -- gsl_mm: gsl_core + CSR + mailbox + replay DMA (Avalon-MM), board files in board/
#   make            build, then replay every ../core recording through gsl_mm and compare
#                   the mailbox contents with the ../core logs (run `make` in ../core first)
#   make build      Verilator build only
#   make clean

PY        ?= python3
FRAME_DIV ?= 700
CR := ../core
FR := ../frontend
DE := ../detect
CO := ../corr

RTL = gsl_mm.v gsl_mbox.v gsl_replay_dma.v $(CR)/gsl_core.v $(CR)/evt_sched.v \
      $(FR)/replay_src.v $(FR)/timebase.v $(FR)/fe_cond.v $(FR)/mb_decim.v $(FR)/cap_ring.v $(FR)/hb_dec2.v \
      $(DE)/s1fe_top.v $(DE)/s1_stream.v $(DE)/s1_cand.v $(DE)/s1_feat.v $(DE)/s1_tail.v \
      $(CO)/fft_sdp_ram.v $(CO)/fft_buf_bank.v $(CO)/fft2048_twiddle_rom.v $(CO)/fft2048_bfly.v \
      $(CO)/fft2048.v $(CO)/xspec_unit.v $(CO)/xspec.v $(CO)/gcc_loader.v $(CO)/peak_search.v \
      $(CO)/gcc_engine.v

all: build run

build: obj_dir/Vtb_gsl_mm

obj_dir/Vtb_gsl_mm: $(RTL) tb_gsl_mm.v
	cp $(CR)/*.hex . 2>/dev/null; rm -f core_*.hex
	verilator --binary --timing -O3 -j 2 --x-assign fast --x-initial fast -Wno-fatal -Wno-lint \
	    -Wno-style -Wno-WIDTH -Wno-INITIALDLY -GFRAME_DIV=$(FRAME_DIV) -I$(DE) \
	    --top-module tb_gsl_mm -o Vtb_gsl_mm tb_gsl_mm.v $(RTL)

run: obj_dir/Vtb_gsl_mm
	$(PY) soc_check.py

clean:
	rm -rf obj_dir soc_*_x.txt soc_*_y.txt soc_*_ev.txt soc_raw.txt *.hex __pycache__

.PHONY: all build run clean
