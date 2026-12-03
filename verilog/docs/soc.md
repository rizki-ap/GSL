# soc — processor interface (gsl_mm) and board

`gsl_core` wrapped for a processor: Avalon-MM registers, a result mailbox, processor jobs and a replay DMA. Built for Nios V; the interface is processor-neutral. `../boards/de10_standard/` has the DE10-Standard top level, project scripts, the bring-up program and `board_check.py`.

```
cd verilog/sim
make core     # first: soc compares against the core logs
make soc      # build, every core recording + overflow test; ends: gsl_mm: PASSED
```

- **Status:** passes in simulation (Verilator 5.020). Not yet on the board.
- **Interface specification:** `c1_interface.md` (register map, message format, processor jobs, replay DMA, Platform Designer system).
- **Version:** 2026-11-16 (v2: `det` events, xcorr engine, processor jobs).

## Files

Files: RTL in `../rtl/`, ROMs in `../rom/`, models and generators in `../model/`, testbenches and check scripts in `../sim/` (one `Makefile` there).

| File | What it is |
|---|---|
| `gsl_mm.v` | Top: Avalon-MM slave (64 KB window, read latency 2), 31 configuration registers, processor-job registers, soft reset, IRQ; instantiates `gsl_core`, `gsl_mbox`, `replay_dma` |
| `gsl_mbox.v` | Mailbox: serialises events, tails, jobs, late jobs and results (with lag windows) into an 8192-word ring; whole messages or nothing |
| `replay_dma.v` | Avalon-MM read master: streams a recording from SDRAM into `replay_src`; loop mode |
| `../syn/gsl_mm_hw.tcl` | Platform Designer component ("GSL detector (gsl_mm)") |
| `tb_gsl_mm.v` | Testbench: SDRAM model with random wait states; a processor model that uses only the bus and submits the processor jobs |
| `soc_check.py` | Runs every `make core` recording through `gsl_mm` and compares with the core logs; overflow test |
| `c1_interface.md` | The specification |
| `../boards/de10_standard/` | DE10-Standard: `gsl_top.v`, `create_project.tcl`, `gsl_sc.tcl` (System Console), `software/main.c` (Nios V bring-up), `board_check.py`, `readme.md` |

## Results (2026-11-16, Verilator, FRAME_DIV 700)

| Check | Result |
|---|---|
| Cipatat rec-m16 (2.0 s, 2 processor jobs) | 779 log lines identical to the core run, same order; x / y streams byte-identical |
| Cipatat rec-minimi (3.0 s, 7 processor jobs) | 3066 log lines identical, same order; x / y streams byte-identical |
| Health | no mailbox drops, late jobs, overflows, underflows, result errors or `det` late candidates |
| Overflow (rec-minimi, processor 20000 cycles slower per word, no processor jobs) | 11 messages dropped and counted; 8 of 17 results arrived, all complete and identical |
| `boards/de10_standard/board_check.py selftest` on the raw mailbox words of rec-m16 | PASS |

rec-ak47-2 and rec-ak47-3 pass in `make core` but were not run through `gsl_mm` (simulation time).

## Notes

- **Configuration** should change only while stopped, followed by a soft reset (`CTRL` bit 2). The `det` thresholds are build-time constants (`../rtl/det_cfg.vh`).
- **Loop passes** are not bit-identical (filter and tracker states carry over the wrap).
