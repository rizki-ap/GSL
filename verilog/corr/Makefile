# corr -- correlation engine: fft2048, xspec (XCORR / PHAT), gcc_loader, peak_search, gcc_engine
#   make              ROMs -> engine unit test (Verilator) -> bit-exact + accuracy check
#   make roms         twiddles, rsqrt ROM, xcorr band weights + taper (gen_corr_rom.py)
#   make fft          fft2048 unit test (Icarus) vs its bit-true model
#   make FS=48000     weights for a 48 kHz build (xcw_48k.hex)
#   make clean
# Needs Python 3 (numpy, scipy), Verilator 5, Icarus (fft only).

PY  ?= python3
FS  ?= 100000
RTL = fft_sdp_ram.v fft_buf_bank.v fft2048_twiddle_rom.v fft2048_bfly.v fft2048.v \
      xspec_unit.v xspec.v gcc_loader.v peak_search.v gcc_engine.v ../frontend/cap_ring.v
ROMS = tw2048_re.hex tw2048_im.hex rsqrt1024.hex xcw_100k.hex taper256.hex

all: roms engine

roms: $(ROMS)
tw2048_re.hex tw2048_im.hex: gen_twiddle2048.py
	$(PY) gen_twiddle2048.py
rsqrt1024.hex: gen_rsqrt_rom.py
	$(PY) gen_rsqrt_rom.py
xcw_100k.hex taper256.hex: gen_corr_rom.py
	$(PY) gen_corr_rom.py --fs $(FS)

obj_dir/Vtb_gcc_engine: $(RTL) tb_gcc_engine.v
	verilator --binary --timing -O3 -Wno-fatal -Wno-lint -Wno-style \
	    --top-module tb_gcc_engine -o Vtb_gcc_engine tb_gcc_engine.v $(RTL)

engine: roms obj_dir/Vtb_gcc_engine
	$(PY) corr_check.py prepare
	./obj_dir/Vtb_gcc_engine
	$(PY) corr_check.py check

fft: tw2048_re.hex tw2048_im.hex
	iverilog -g2005 -o tb_fft2048.vvp tb_fft2048.v fft_sdp_ram.v fft_buf_bank.v \
	    fft2048_twiddle_rom.v fft2048_bfly.v fft2048.v
	vvp -n tb_fft2048.vvp
	$(PY) fft2048_model.py check tb_vec_*.txt

clean:
	rm -rf obj_dir tb_fft2048.vvp tb_vec_*.txt cj_jobs.txt cj_ring_*.hex cj_out_*.txt cj_prep.json __pycache__

.PHONY: all roms engine fft clean
