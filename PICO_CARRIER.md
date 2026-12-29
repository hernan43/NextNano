# NextNano Pico shield v1.3.3

This source build targets the Tang Nano 20K on the MiSTeryShield Pico or Pico 2 carrier. It assumes the shield uses the same external SPI pins as the standard Tang Nano 20K build of MiSTeryNano.

Use the FPGA Companion firmware that already runs MiSTeryNano on your shield. Keep your NextZXOS microSD card in the Tang Nano 20K's SD slot and connect the USB keyboard to the Pico shield.

## Build and load into SRAM

Use Gowin EDA 1.9.12.03, the version specified by upstream NextNano. From the extracted folder, run:

```sh
cd source
gw_sh nextNano.tcl
openFPGALoader -b tangnano20k impl/pnr/nextNano_pico_shield_v133.fs
```

This writes the test bitstream to SRAM. Power cycling reloads the existing FPGA flash image. In Gowin Programmer, select SRAM Program for an equivalent temporary load.

After NextZXOS starts, try the arrow keys and Enter. At a BASIC prompt, test a few letters, Backspace, and Shift. If available, the Pico serial console should report `FPGA ready` after the `5C 42` handshake. Keep an eye out for `Unexpected status reply` if the keyboard remains unresponsive.

## Changes

- External Companion SPI now uses FPGA pins 42 (MISO), 41 (MOSI), 56 (CSn), 54 (SCK), and 51 (IRQn).
- The separate external I²S amplifier output is removed to free the shared pins. HDMI still carries audio.
- System status now identifies the core with `5C 42 00`. The SPI receiver retains the final byte after chip select rises so key presses and releases can cross into the core clock domain.
- v1.0.2: the system control target now answers the config request (CMD 8) with `<` followed by zeros. FPGA-Companion's `sys_get_config()` returns without releasing the SPI bus when the first byte is neither `<` nor a gzip header. NextNano left CMD 8 unanswered, so the Pico stopped at "No valid config found" with CS held low, and no key was ever sent.
- v1.1.0: the Next's ESP UART (ports 0x133B, 0x143B, 0x153B, 0x163B) is back. NextNano had removed the UART block. `serial/uart_bridge.vhd` answers the same registers but passes the bytes directly to FPGA-Companion's port 0 instead of a serial line, so the baud rate setting has no effect. 256-byte receive and 64-byte transmit buffers; the ESP receive and transmit interrupts work as before. The Pi UART (UART 1) reads as idle. Stock FPGA-Companion firmware answers on port 0 with its Hayes-style modem (`atssid <name>,<password>`, `atd <host>:<port>`, `ath`, `+++`), not the ESP8266 AT commands NextZXOS's network tools expect.
- v1.1.1: both bridge buffers now use block RAM with a registered read port. v1.1.0 used logic-based RAM and failed routing (810 unrouted nets) on the already crowded GW2AR-18.
- v1.2.0: real time clock. `tang/rtc_ds1307.v` answers on the Next's I2C bus (ports 0x103B/0x113B, address 0x68) like the DS1307 of a real Next, so RTC.SYS, the NextZXOS menu clock, file dates, `.date`, `.time` and nxtp work. FPGA-Companion sends the time it gets by NTP with its SPI time command (sysctrl CMD 10), which also writes the "ZX" signature RTC.SYS checks for at RAM 0x3E/0x3F. The clock then runs on its own and keeps its time across Next resets, but not across a power cycle or FPGA reload; the companion sets it again after each NTP sync (about hourly). Needs the esp-at-0.2 companion firmware (or later) for the local time zone; older firmware sends UTC. NextNano had also tied the I2C clock line off; it is connected again.
- v1.3.0: inputs for the planned ZX Spectrum 48K case board, on NextNano's own pin layout. A ZX Spectrum membrane keyboard (rows A8-A15 on 26, 27, 16, 15, 28, 25, 29, 30, open drain; columns D0-D4 on 73, 74, 80, 85, 77 with pull-ups) is scanned by the Next's own `membrane.vhd` and works together with USB keyboards. A DB9 joystick (up 19, down 31, left 20, right 18, fire 1 17, fire 2 49, active low, after the board's 5 V level shifters) works together with USB gamepads. NMI button on 53 (like F9), reset button on 52: a short press is a soft reset when released, holding it for 2 s is a hard reset. Pins 15-20 no longer drive the onboard LEDs: the A10/A11 LEDs glow faintly from the keyboard scan and the joystick LEDs light while a direction is pressed. On the current MiSTeryShield20k RPiPico the DB9 joystick (pins 25-30) does not work with this build, as those pins are keyboard rows now; USB keyboards and gamepads work as before.
- v1.3.1: tape loading for the ZX Spectrum 48K case board (rev D). The board's 3.5 mm TAPE IN jack feeds an LMV331 comparator whose output goes to FPGA pin 72 (also on the board's FPGA IO header as EAR). The core reads it, synchronized, as the Next's EAR input: port 0xFE bit 6, so `LOAD ""` from a cassette player, phone or PC works like a real Spectrum, and the tape sound is mixed into the HDMI audio. With nothing plugged in the input stays still. The board's FPGA status LED (pin 55) now lights during SD card access. v1.3.0 failed synthesis because it still assigned the onboard LED port it had removed; those assignments are gone. Pin 72 is the MIDI-in pin in MiSTeryNano builds and is pulled up inside the FPGA, and pin 55 is also the onboard MAX98357A amplifier's LRCLK, so a speaker on the Tang's own amplifier may tick during SD access.
- v1.3.2: louder HDMI audio. The Next's mixer output is unsigned (0..8191, normally 0..5998) and was sent to HDMI shifted left by 2, with a large DC offset, so the beeper peaked around -30 dBFS. New `tang/audio_boost.v` removes the DC (first-order high-pass, about 7.5 Hz, at 48 kHz) and applies x16 with saturation: 12 dB louder than v1.3.1, the beeper at about -18 dBFS and three AY channels at full volume at about -5 dBFS. Very loud mixes (everything at full volume at once) clip cleanly instead of wrapping. To change the level, set `GAIN_SHIFT` on `audio_boost_inst` in `tang/ZXNext_tang.sv`: 3 = +6 dB, 4 = +12 dB (default), 5 = +18 dB over v1.3.1.
- v1.3.2 also fixes the DB9 fire buttons. The Next reads joystick bit 4 (B) as the Kempston fire button and bit 5 (C) as fire 2; v1.3.0/1 put DB9 pin 6 (the fire button on Atari/C64/Kempston sticks) on bit 6 (A), so games ignored it and the Next's menus treated it as another button. Pin 6 now goes to B and pin 9 to C. The USB gamepad mapping is unchanged.
- v1.3.3: CPU speed follows NextReg 0x07 again. Upstream NextNano turned every write to 0x07 into 28 MHz (only F8 on a USB keyboard could change it), so 48K games launched from the browser at 3.5 MHz, or a speed chosen in NextZXOS, still ran at 28 MHz: Manic Miner ran far too fast and its beeper music was wrong. Writes now set the speed as on a real Next (0 = 3.5, 1 = 7, 2 = 14, 3 = 28 MHz). F8 still steps through the speeds. Note that ULA memory contention is still off at 3.5 MHz, as in upstream NextNano, so 48K software runs very slightly fast.
