# NextNano Pico shield v1.0.2

This source build targets the Tang Nano 20K on the MiSTeryShield Pico or Pico 2 carrier. It assumes the shield uses the same external SPI pins as the standard Tang Nano 20K build of MiSTeryNano.

Use the FPGA Companion firmware that already runs MiSTeryNano on your shield. Keep your NextZXOS microSD card in the Tang Nano 20K's SD slot and connect the USB keyboard to the Pico shield.

## Build and load into SRAM

Use Gowin EDA 1.9.12.03, the version specified by upstream NextNano. From the extracted folder, run:

```sh
cd source
gw_sh nextNano.tcl
openFPGALoader -b tangnano20k impl/pnr/nextNano_pico_shield_v102.fs
```

This writes the test bitstream to SRAM. Power cycling reloads the existing FPGA flash image. In Gowin Programmer, select SRAM Program for an equivalent temporary load.

After NextZXOS starts, try the arrow keys and Enter. At a BASIC prompt, test a few letters, Backspace, and Shift. If available, the Pico serial console should report `FPGA ready` after the `5C 42` handshake. Keep an eye out for `Unexpected status reply` if the keyboard remains unresponsive.

## Changes

- External Companion SPI now uses FPGA pins 42 (MISO), 41 (MOSI), 56 (CSn), 54 (SCK), and 51 (IRQn).
- The separate external I²S amplifier output is removed to free the shared pins. HDMI still carries audio.
- System status now identifies the core with `5C 42 00`. The SPI receiver retains the final byte after chip select rises so key presses and releases can cross into the core clock domain.
- v1.0.2: the system control target now answers the config request (CMD 8) with `<` followed by zeros. FPGA-Companion's `sys_get_config()` returns without releasing the SPI bus when the first byte is neither `<` nor a gzip header. NextNano left CMD 8 unanswered, so the Pico stopped at "No valid config found" with CS held low, and no key was ever sent.
