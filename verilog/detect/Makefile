# verilog/detect -- Stage-1 feature front end
#   make gen                      constants, coefficient ROMs, s1fe_cfg_<fs>.vh (100k, 48k, 51k2)
#   make compare                  FPGA model vs python/gs_det_events.py on the Cipatat development cuts
#   make check WAV=<file.wav>     RTL vs bit-true model (Verilator), whole recording
#   make check-all                RTL vs model on the development cuts
# Needs Python 3 (numpy, scipy; numba optional but ~100x faster) and Verilator 5 (or Icarus: SIM=icarus).

PY  ?= python3
SIM ?= verilator
CIP  = ../../sound/Cipatat
DEV  = $(CIP)/shot-01_audio_4ch_cut.wav $(CIP)/shot-02_audio_4ch_cut.wav $(CIP)/shot-03_audio_4ch_cut.wav \
       $(CIP)/shot-04_audio_4ch_cut.wav $(CIP)/shot-05_audio_4ch_cut.wav $(CIP)/shot-06_audio_4ch_cut.wav \
       $(CIP)/shot-15_audio_4ch_cut.wav $(CIP)/shot-16_audio_4ch_cut.wav $(CIP)/shot-17_audio_4ch_cut.wav
WAV ?= $(CIP)/shot-01_audio_4ch_cut.wav
FRAME_DIV ?= 700

.PHONY: gen compare check check-all clean
gen:
	$(PY) gen_s1fe.py

compare: gen
	$(PY) cmp_python.py $(DEV)

check: gen
	$(PY) run_s1fe.py $(WAV) --sim $(SIM) --frame-div $(FRAME_DIV)

check-all: gen
	@for f in $(DEV); do $(PY) run_s1fe.py $$f --sim $(SIM) --frame-div $(FRAME_DIV) | tail -1; done

clean:
	rm -rf work __pycache__
