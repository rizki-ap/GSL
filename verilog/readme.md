# verilog — FPGA design of the gunshot detector / locator

The FPGA follows the current Python detector: **Stage 1** `python/gs_det_events.py` (method `classify`) → `detect/` (`s1fe`); **Stage 2** `python/gs_det_tdoa.py` (method `xcorr`) → `corr/` (`gcc_engine`). Shot assembly, the MB band choice, MB retries, bearing and range run on the processor.

| Folder | Contents |
|---|---|
| `frontend/` | Replay source, timebase, conditioning (`fe_cond`), MB decimator, capture rings |
| `detect/` | `s1fe`: Stage-1 SW / MB? event detector |
| `corr/` | Correlation engine: loader with taper, `fft2048`, `xspec` (XCORR / PHAT), `peak_search` |
| `core/` | `gsl_core` (everything above) and `evt_sched` |
| `soc/` | `gsl_mm`: CSR, mailbox, processor jobs, replay DMA; `board/` for the DE10-Standard |
| `docs/` | `fpga_blocks.md` (block specification), `timing_budget.md`, `SIMULATION.md` (Verilator / make), `MODELSIM_QUARTUS.md` (ModelSim / Questa and Quartus 24.1 on Windows) |
| `msim/` | `run_msim.py`: runs every testbench in ModelSim / Questa without make; wave setups |
| `quartus/` | `syn_check.tcl`: Quartus synthesis / fit / timing check of the detector alone |

Quick start on Windows with ModelSim / Questa (Python 3 with numpy and scipy): `cd msim` then `py run_msim.py all` — see `docs/MODELSIM_QUARTUS.md`.

Quick start (Ubuntu / WSL, Verilator 5, Python 3 with numpy and scipy):

```
cd detect && make gen && cd ../corr && make && cd ../core && make && cd ../soc && make
```

Every block is bit-exact against its Python model in simulation (Verilator, and Icarus as a 4-state check); the Quartus check is `quartus/syn_check.tcl`. See `docs/fpga_blocks.md` §6 and §8 for results and open items.
