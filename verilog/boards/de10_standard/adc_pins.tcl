# ============================================================
# adc_pins.tcl — ADC interface pins on the DE10-Standard GPIO header
#                + the 50 MHz clock source (Milestone D)
#
# Sourced by create_project.tcl (inside the open project), or by hand:
#   quartus_sh -t adc_pins.tcl gsl_board      (adds the pins to gsl_board.qsf)
#
# Device: 5CSXFC6D6F31C6. Every FPGA pin below is Terasic's, taken from
# verilog/DE10_Standard_default.qsf (GPIO[n] -> PIN_xx); the header pin
# numbers follow Terasic's 2 x 20 GPIO header layout:
#   pins  1-10  GPIO[0..9]     pin 11 = 5 V     pin 12 = GND
#   pins 13-28  GPIO[10..25]   pin 29 = 3.3 V   pin 30 = GND
#   pins 31-40  GPIO[26..35]
# (check against the board's GPIO header figure before wiring)
#
# ADC: AD7606B in SERIAL mode (PAR/SER SEL = 1), V1..V4 used, read on DOUTA
# (64 bits per conversion; 100 kHz x 64 bit = 6.4 Mbit/s, SCLK <= 25 MHz).
# VDRIVE of the ADC = 3.3 V from header pin 29, so every pin is 3.3-V LVTTL.
#
# | Signal        | Dir  | AD7606B pin        | GPIO     | FPGA pin | Header pin |
# |---------------|------|--------------------|----------|----------|------------|
# | CLOCK_50      | in   | (board oscillator) | -        | PIN_AF14 | -          |
# | ADC_CS_N      | out  | CS                 | GPIO[10] | PIN_AG1  | 13         |
# | ADC_SCLK      | out  | RD/SCLK            | GPIO[11] | PIN_AG2  | 14 (next to GND 12) |
# | ADC_BUSY      | in   | BUSY               | GPIO[12] | PIN_AG3  | 15         |
# | ADC_DOUTA     | in   | DB7/DOUTA          | GPIO[13] | PIN_AG5  | 16         |
# | ADC_CONVST    | out  | CONVST (A and B)   | GPIO[14] | PIN_AG6  | 17         |
# | ADC_DOUTB     | in   | DB8/DOUTB (spare)  | GPIO[15] | PIN_AG7  | 18         |
# | ADC_FRSTDATA  | in   | FRSTDATA           | GPIO[16] | PIN_AG8  | 19         |
# | ADC_RESET     | out  | RESET              | GPIO[17] | PIN_AF4  | 20         |
# | ADC_OS[0]     | out  | OS0                | GPIO[18] | PIN_AF5  | 21         |
# | ADC_OS[1]     | out  | OS1                | GPIO[19] | PIN_AF6  | 22         |
# | ADC_OS[2]     | out  | OS2                | GPIO[20] | PIN_AF8  | 23         |
# | ADC_RANGE     | out  | RANGE              | GPIO[21] | PIN_AF9  | 24         |
# | ADC_STBY_N    | out  | STBY               | GPIO[22] | PIN_AF10 | 25         |
# | ADC_SER_SEL   | out  | PAR/SER SEL (=1)   | GPIO[23] | PIN_AE7  | 26         |
# | GPS_PPS       | in   | (GNSS PPS, spare)  | GPIO[24] | PIN_AE9  | 27         |
# | 3.3 V         | pwr  | VDRIVE             | -        | -        | 29         |
# | GND           | pwr  | AGND/DGND          | -        | -        | 12, 30     |
#
# GPIO[0..9] and GPIO[25..35] stay free. The fast group (CS, SCLK, BUSY,
# DOUTA, CONVST) sits on header pins 13-17, next to GND pin 12.
# ============================================================
package require ::quartus::project
if {[llength $argv] > 0 && ![is_project_open]} {
    project_open [lindex $argv 0]
    set close_after 1
} else {
    set close_after 0
}

# ---- clock source: 50 MHz board oscillator (the PLL makes the 100 MHz system clock) ----
set_location_assignment PIN_AF14 -to CLOCK_50
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to CLOCK_50

# ---- ADC interface (pin, signal) ----
foreach {pin sig} {
    PIN_AG1  ADC_CS_N
    PIN_AG2  ADC_SCLK
    PIN_AG3  ADC_BUSY
    PIN_AG5  ADC_DOUTA
    PIN_AG6  ADC_CONVST
    PIN_AG7  ADC_DOUTB
    PIN_AG8  ADC_FRSTDATA
    PIN_AF4  ADC_RESET
    PIN_AF5  ADC_OS[0]
    PIN_AF6  ADC_OS[1]
    PIN_AF8  ADC_OS[2]
    PIN_AF9  ADC_RANGE
    PIN_AF10 ADC_STBY_N
    PIN_AE7  ADC_SER_SEL
    PIN_AE9  GPS_PPS
} {
    set_location_assignment $pin -to $sig
    set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to $sig
}

# outputs: 8 mA drive; inputs registered in the I/O cell (fast, fixed timing)
foreach sig {ADC_CS_N ADC_SCLK ADC_CONVST ADC_RESET ADC_OS[0] ADC_OS[1] ADC_OS[2] ADC_RANGE ADC_STBY_N ADC_SER_SEL} {
    set_instance_assignment -name CURRENT_STRENGTH_NEW 8MA -to $sig
}
foreach sig {ADC_SCLK ADC_CS_N ADC_CONVST} {
    set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to $sig
}
foreach sig {ADC_BUSY ADC_DOUTA ADC_DOUTB ADC_FRSTDATA GPS_PPS} {
    set_instance_assignment -name FAST_INPUT_REGISTER ON -to $sig
}
if {$close_after} {
    export_assignments
    project_close
}
