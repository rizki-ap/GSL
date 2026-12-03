# DE10-Nano (5CSEBA6U23I7)

No board project yet. The detector RTL is checked for this part with the board-independent synthesis script:

```
cd verilog/syn
quartus_sh -t syn_check.tcl gsl_core de10nano 80mhz
quartus_sh -t syn_compare.tcl gsl_core 80mhz          # side by side with the DE10-Standard build
```

- **Timing:** 100 MHz fails on this speed grade (I7: −1.5 ns at −40 °C); 80 MHz passes (+0.55 ns). The design needs about 36 MHz.
- **Resources:** same fabric as the DE10-Standard part (41,910 ALMs, 553 M10K, 112 DSP).
- **Board differences for a later project:** no SDRAM on the FPGA side (only HPS DDR3), so a Nios V program cannot run from SDRAM; the HPS (lightweight bridge for `gsl_mm`, FPGA-to-HPS SDRAM port for replay) is the natural processor here.
- **Pins:** Terasic's `DE10_Nano_Default.qsf` is in `devices/FPGA-SoC/`. A board folder here would hold `gsl_top.v`, pins, `.sdc` and `create_project.tcl`, as in `../de10_standard/`.
