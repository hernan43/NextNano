//============================================================================
//  ZX Spectrum Next 
//  Simplified version for Tang Nano 20K
//  Based on MiSTer port by Alexey Melnikov
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 2 of the License, or (at your option)
//  any later version.
//
//============================================================================

module ZXNext_tang
(
    // Master input clock
    input         clk_27m,

    // Buttons (active low on Tang Nano 20K)
    input   [1:0]   btn,

    // ZX Spectrum membrane keyboard: rows A8-A15 (open drain, driven low
    // one at a time), columns D0-D4 (pulled up, low = key down). The
    // columns on pins 80 and 85 share the SD slot's unused DAT2/DAT1 lines.
    output  [7:0]   kbd_row,
    input   [4:0]   kbd_col,

    // DB9 joystick from the board's 5 V to 3.3 V buffers, active low.
    // Pins 17-20 also carry the Tang's onboard LEDs, which light while
    // a direction is pressed.
    input           joy_up_n,
    input           joy_down_n,
    input           joy_left_n,
    input           joy_right_n,
    input           joy_fire1_n,
    input           joy_fire2_n,

    // NMI and reset buttons, switches to GND
    input           btn_nmi_n,
    input           btn_reset_n,

    // v1.3.1: tape EAR input from the case board's comparator (open drain,
    // pulled up on the board), and the board's FPGA status LED (high = on)
    input           tape_ear,
    output          led_fpga,

    
	// interface to external FPGA companion - USB KEYBOARD and gamepads
	inout wire [4:0]	m0s,

    //connection is used with a M0S Dock
	input wire	spi_sclk,
	input wire	spi_csn,
	output wire	spi_dir,
	input wire	spi_dat,
	output wire	spi_irqn,

    // SDRAM interface
    output          O_sdram_clk,
    output          O_sdram_cke,
    output          O_sdram_cs_n,
    output          O_sdram_cas_n,
    output          O_sdram_ras_n,
    output          O_sdram_wen_n,
    output  [10:0]  O_sdram_addr,
    output  [1:0]   O_sdram_ba,
    output  [3:0]   O_sdram_dqm,
    inout   [31:0]  IO_sdram_dq,

    // Physical SD card interface
    output        SD_SCK,
    output        SD_MOSI,
    input         SD_MISO,
    output        SD_CS,

    // input SD_D1,
    // input SD_D2,

    // UART interface
    // input         UART_RX,
    // output        UART_TX,

    // output              lcd_dclk,	
    // output              lcd_hs,    //lcd horizontal synchronization
    // output              lcd_vs,    //lcd vertical synchronization        
    // output              lcd_de,    //lcd data enable     
    // output 	  [4:0]     lcd_r,     //lcd red
    // output 	  [5:0]     lcd_g,     //lcd green
    // output 	  [4:0]     lcd_b	   //lcd blue

    output            O_tmds_clk_p    ,
    output            O_tmds_clk_n    ,
    output     [2:0]  O_tmds_data_p   ,//{r,g,b}
    output     [2:0]  O_tmds_data_n   

);

    wire        UART_RX = 1'b1;
    wire        UART_TX;

wire sdram_ready;

//============================================================================
// Clock generation
//============================================================================

wire clk_sys, CLK_14, CLK_7, CLK_140, CLK_140_P /*synthesis syn_keep=1*/;


// Video output (directly from core)
    wire  [2:0] RGB_R;
    wire  [2:0] RGB_G;
    wire  [2:0] RGB_B;
    wire        HSYNC_n;
    wire        VSYNC_n;
    wire        HBLANK_n;
    wire        VBLANK_n;

    // Joystick interface (directly from core)
    // active high = X Z Y START A C B U D L R
    wire UART_TX_orig;           
    // reg  [11:0] joy_left = 0; // 12'b111111111111;    // Zmień z [10:0]
    reg  [11:0] joy_right = 0; // 12'b111111111111;   // Zmień z [10:0]
    wire i2c_sda_i;              // I2C SDA as the core reads it (see rtc_ds1307 below)

  // assign led[0] = SD_CS;
  // assign led[1] = SD_MOSI;
  // assign led[2] = SD_MISO;
  // assign led[3] = 1'b1;
  // assign led[4] = 1'b1;
  // assign led[5] = VBlank_n;

    // Audio output (directly from core)
    wire [11:0] AUDIO_L;
    wire [11:0] AUDIO_R;

    // PS/2 keyboard interface (directly from core)
    reg  [10:0] ps2_key = 11'b00000000000;

wire [7:0] companion_dx, companion_dy;
wire       companion_strobe;
wire [1:0] companion_btns;

    // PS/2 mouse interface (directly from core)
    reg  [24:0] ps2_mouse;
    reg   [7:0] ps2_mouse_ext;

reg companion_strobe_prev;
always @(posedge clk_sys) companion_strobe_prev <= companion_strobe;
wire packet_arrived = (companion_strobe ^ companion_strobe_prev);

reg signed [7:0] dx_held, dy_held;
reg              ps2_mouse_strobe;

always @(posedge clk_sys) begin
    if (packet_arrived) begin
        dx_held          <= companion_dx;
        dy_held          <= -companion_dy;        // flip Y (jak zauważyłeś)
        ps2_mouse_strobe <= ~ps2_mouse_strobe;
    end
end

assign ps2_mouse = {
    ps2_mouse_strobe,
    dy_held,
    dx_held,
    5'b00000,
    1'b0,                // M
    companion_btns[1],   // R
    companion_btns[0]    // L
};
assign ps2_mouse_ext = 8'b00000000;


    // I2C interface (directly from core, for RTC)
    wire        i2c_scl_o;
    wire        i2c_sda_o;

    // DS1307 emulation on the I2C bus, time set by the companion (NTP)
    wire        rtc_sda;
    wire        rtc_set;
    wire  [7:0] rtc_year, rtc_month, rtc_day, rtc_hour, rtc_min, rtc_sec;
    assign i2c_sda_i = i2c_sda_o & rtc_sda;   // open drain bus: wired AND

    rtc_ds1307 #(.CLK_HZ(28125000)) rtc_inst (
        .clk       (clk_sys),
        .scl_in    (i2c_scl_o),
        .sda_in    (i2c_sda_o),
        .sda_out   (rtc_sda),
        .set       (rtc_set),
        .set_year  (rtc_year),
        .set_month (rtc_month),
        .set_day   (rtc_day),
        .set_hour  (rtc_hour),
        .set_min   (rtc_min),
        .set_sec   (rtc_sec)
    );

    // Directly from core
    wire  [1:0] cpu_speed;

    wire [2:0] ram_debug_state;



wire pll_locked /*synthesis syn_keep=1*/;
wire sdram_pll_locked /*synthesis syn_keep=1*/;

Gowin_rPLL pll_inst (
    .clkin(clk_27m),
    .clkout(CLK_140),       // 140MHz - 0 phase
    .clkoutp(CLK_140_P),    // 140MHz - 180 phase for SDRAM
    .clkoutd(clk_sys),
    //  .clkoutd(),
    .lock(pll_locked)
);

wire clk_hdmi_pixel;    // 27 MHz
wire clk_hdmi_5x;       // 135 MHz
wire hdmi_pll_lock;

clk_hdmi_gowin hdmi_rpll
(
    .clkin_27(clk_sys),      // Tang Nano 20K HDMI crystal 27 MHz
    .clk_pixel_x5(clk_hdmi_5x),  // 135 MHz
    .clk_pixel(clk_hdmi_pixel),    // 27 MHz (dzielone z clk_pixel_x5 ÷5)
    .pll_locked(hdmi_pll_lock)
);

// CLKDIV #(
//   .DIV_MODE("4"),
//   .GSREN("false")
// ) CLKDIV_I1 (
//   .CLKOUT (clk_sys),
//   .HCLKIN (CLK_140),
//   .RESETN (pll_locked), 
//   .CALIB  (1'b1)
// );



//============================================================================
// Reset generation
//============================================================================

// wire hw_reset = btn[0];  // Przycisk resetu (active-low na Tang Nano)
wire hw_reset = 1'b0;

wire button0 = btn[0];
wire button1 = btn[1];

reg [25:0] reset_counter = 0;
wire reset_done = reset_counter[25];

always @(posedge clk_sys or negedge pll_locked) begin
    if (!pll_locked)
        reset_counter <= 0;
    else if (sdram_ready && !reset_done)   // <-- CHANGED: wait for SDRAM
        reset_counter <= reset_counter + 1;
end

wire reset = !reset_done || hw_reset;

reg [15:0] extra_delay = 0;
wire next_reset = reset || (extra_delay != 4096);

wire machine_reset;

always @(posedge clk_sys) begin
    if (reset)
        extra_delay <= 0;
    else if (extra_delay != 4096)
        extra_delay <= extra_delay + 1;
end

CLKDIV #(
  .DIV_MODE("2"),
  .GSREN("false")
) CLKDIV_I2 (
  .CLKOUT (CLK_14),
  .HCLKIN (clk_sys),
  .RESETN (pll_locked), 
  .CALIB  (1'b0)
);

CLKDIV #(
  .DIV_MODE("4"),
  .GSREN("false")
) CLKDIV_I3 (
  .CLKOUT (CLK_7),
  .HCLKIN (clk_sys),
  .RESETN (pll_locked), 
  .CALIB  (1'b0)
);

// CLKDIV2 #(
//   .GSREN("false")
// ) CLKDIV_I3 (
//   .CLKOUT (CLK_7),
//   .HCLKIN (CLK_14),
//   .RESETN (pll_locked)
// );



//============================================================================
// Default configuration values (replacing status bits from HPS)
//============================================================================

// Default settings - adjust as needed
localparam CFG_CPU_SPEED_SW  = 1'b0;       // CPU speed switch: 0 = normal
localparam CFG_JOYSTICK_SWAP = 1'b0;       // Joystick swap: 0 = no swap
// localparam CFG_MACHINE_ID    = 8'hDA;      // Machine ID: DA = ZX Next MISTER
// localparam CFG_MACHINE_ID    = 8'b00001010; //NEXT
localparam CFG_MACHINE_ID    = 8'b00001000; //emu
localparam CFG_BOARD_ISSUE   = 4'h0;       // Board issue: 0 = issue 4
localparam CFG_CENTER_IMAGE  = 1'b0;       // Center image: 1 = yes

// 0000 1000 	EMULATORS
// 0000 1010 	ZX Spectrum Next
// 1111 1010 	ZX Spectrum Next Anti-brick
// 1001 1010 	ZX Spectrum Next Core on UnAmiga Reloaded
// 1010 1010 	ZX Spectrum Next Core on UnAmiga
// 1011 1010 	ZX Spectrum Next Core on SiDi
// 1100 1010 	ZX Spectrum Next Core on MIST
// 1101 1010 	ZX Spectrum Next Core on MiSTer
// 1110 1010 	ZX Spectrum Next Core on ZX-DOS 

//============================================================================
// RAM interface signals
//============================================================================

wire [20:0] RAM_A_ADDR;
wire        RAM_A_REQ;
wire        RAM_A_REQ_LEVEL;
wire        RAM_A_CYCLE;
wire        RAM_A_RD_n;
wire  [7:0] RAM_A_DI;
wire  [7:0] RAM_A_DO;

wire        RAM_A_WAIT;

wire [20:0] RAM_B_ADDR;
wire        RAM_B_REQ;
wire  [7:0] RAM_B_DO;
wire  [5:0] RAM_DEBUG_FLAGS;

//============================================================================
// SDRAM controller
//============================================================================

ram u_sdram (
    .clk_ram(clk_sys),
    .clk(CLK_140),
    .clk_sdram(CLK_140_P),
    .init(~pll_locked),
    .sdram_ready(sdram_ready), 
    //.PORTA_DIAG(RAM_DEBUG_FLAGS),
    //.uart_tx(UART_TX),
    //.debug_state(ram_debug_state),
    //.debug_ch0_busy(debug_ch0_busy),
    //.debug_cache_hit(debug_cache_hit),
    //.debug_sdram_op(debug_sdram_op),
    
    .O_sdram_clk(O_sdram_clk),
    .O_sdram_cke(O_sdram_cke),
    .O_sdram_cs_n(O_sdram_cs_n),
    .O_sdram_cas_n(O_sdram_cas_n),
    .O_sdram_ras_n(O_sdram_ras_n),
    .O_sdram_wen_n(O_sdram_wen_n),
    .O_sdram_addr(O_sdram_addr),
    .O_sdram_ba(O_sdram_ba),
    .O_sdram_dqm(O_sdram_dqm),
    .IO_sdram_dq(IO_sdram_dq),
    
    .RAM_A_ADDR(RAM_A_ADDR),
    .RAM_A_REQ(RAM_A_REQ),
    .RAM_A_REQ_LEVEL(RAM_A_REQ_LEVEL),
    .RAM_A_CYCLE(RAM_A_CYCLE),
    .RAM_A_RD_n(RAM_A_RD_n),
    .RAM_A_DI(RAM_A_DI),
    .RAM_A_DO(RAM_A_DO),
    .RAM_A_WAIT(RAM_A_WAIT),
    
    .RAM_B_ADDR(RAM_B_ADDR),
    .RAM_B_REQ(RAM_B_REQ),
    .RAM_B_DO(RAM_B_DO),
    .port_reset(machine_reset)
    //.debug_phase_bypass(~btn[1])
);


//============================================================================
// Physical SD card signals (directly from core)
//============================================================================

wire sdss0;
wire sdss1;
wire sdclk;
wire sdmosi;
wire sdmiso = SD_MISO;

// assign SD_CS   = sdss0;
// assign SD_SCK  = sdclk;
// assign SD_MOSI = sdmosi;

// assign SD_CS   = reset ? 1'b1 : sdss0;  // deselect w resecie
// assign SD_SCK  = reset ? 1'b0 : sdclk;    // brak zegara w resecie
// assign SD_MOSI = reset ? 1'b0 : sdmosi;   // spokojna linia danych

// assign SD_CS   = sdss0;  // deselect w resecie
// assign SD_SCK  = sdclk;    // brak zegara w resecie
// assign SD_MOSI = sdmosi;   // spokojna linia danych

assign SD_CS   = next_reset ? 1'b1 : sdss0;
assign SD_SCK  = next_reset ? 1'b0 : sdclk;
assign SD_MOSI = next_reset ? 1'b0 : sdmosi;

//============================================================================
// Video signals
//============================================================================

wire [2:0] rgb_r;
wire [2:0] rgb_g;
wire [2:0] rgb_b;
wire HBlank_n, VBlank_n;
wire HSync_n, VSync_n;
wire ntsc;

assign RGB_R    = rgb_r;
assign RGB_G    = rgb_g;
assign RGB_B    = rgb_b;
assign HSYNC_n  = HSync_n;
assign VSYNC_n  = VSync_n;
assign HBLANK_n = HBlank_n;
assign VBLANK_n = VBlank_n;

//============================================================================
// Audio signals
//============================================================================

wire [11:0] aud_l, aud_r;

assign AUDIO_L = aud_l;
assign AUDIO_R = aud_r;

//============================================================================
// ZX Next core instantiation
//============================================================================

wire [5:0] dbg_leds;
// assign led = dbg_leds;



// reg [5:0] led_reg;
// assign led = led_reg;

// always @(posedge clk_sys) begin
//     if (reset)
//         led_reg <= 6'b111111;
//     else if (RAM_A_ADDR == 21'h0004B00F && RAM_A_DO == 8'h90)
//         led_reg[0] <= 1'b0;
// end


reg req_during_reset = 0;
always @(posedge clk_sys) begin
    if (next_reset && RAM_A_REQ)
        req_during_reset <= 1;
end



wire [7:0] cpu_di_dbg;



reg cpu_speed_set_enable = 1'b1;

// always @(posedge clk_sys) begin
//     if (button0 == 1 && button1 == 1)
//         cpu_speed_set_enable <= 1'b0;
// end

wire [127:0] usb_hid_keyboard;

wire hdmi_pixel_en;
wire hdmi_lock;

wire cpu_cen_14;
wire cpu_cep_14;
wire cpu_cen;
wire cpu_cep;

wire [12:0] zxn_audio_R;
wire [12:0] zxn_audio_L;

reg [11:0] joy_left;
wire [7:0] joystick0;

//============================================================================
// Membrane keyboard, DB9 joystick, NMI and reset buttons
//============================================================================

// keyboard rows: open drain, 0 pulls the row low, 1 releases it
wire [7:0] kbd_rows;
genvar gi;
generate
    for (gi = 0; gi < 8; gi = gi + 1) begin : g_kbd_row
        assign kbd_row[gi] = kbd_rows[gi] ? 1'bz : 1'b0;
    end
endgenerate

// keyboard columns, joystick and buttons come from outside: synchronize
reg [4:0] kbd_col_m = 5'h1f, kbd_col_s = 5'h1f;
reg [7:0] direct_m = 8'hff, direct_s = 8'hff;
always @(posedge clk_sys) begin
    kbd_col_m <= kbd_col;
    kbd_col_s <= kbd_col_m;
    direct_m  <= { btn_reset_n, btn_nmi_n, joy_fire2_n, joy_fire1_n,
                   joy_up_n, joy_down_n, joy_left_n, joy_right_n };
    direct_s  <= direct_m;
end

// tape EAR input: asynchronous, so synchronize like the other inputs
reg tape_ear_m = 1'b1, tape_ear_s = 1'b1;
always @(posedge clk_sys) begin
    tape_ear_m <= tape_ear;
    tape_ear_s <= tape_ear_m;
end

// DB9 joystick, active high: fire2 fire1 up down left right
wire [5:0] db9 = ~direct_s[5:0];

// buttons: debounced (input stable for ~10 ms at 28 MHz)
reg [18:0] nmi_cnt = 0, rst_cnt = 0;
reg nmi_pressed = 1'b0, rst_pressed = 1'b0;
always @(posedge clk_sys) begin
    if ((~direct_s[6]) == nmi_pressed) nmi_cnt <= 0;
    else if (&nmi_cnt) begin nmi_pressed <= ~direct_s[6]; nmi_cnt <= 0; end
    else nmi_cnt <= nmi_cnt + 1'b1;

    if ((~direct_s[7]) == rst_pressed) rst_cnt <= 0;
    else if (&rst_cnt) begin rst_pressed <= ~direct_s[7]; rst_cnt <= 0; end
    else rst_cnt <= rst_cnt + 1'b1;
end

// reset button: a press is a soft reset when it is let go; held for two
// seconds it is a hard reset (like F1), straight away
reg [26:0] rst_hold = 0;
reg rst_pressed_d = 1'b0, rst_hard_done = 1'b0;
reg reset_btn_soft = 1'b0, reset_btn_hard = 1'b0;
always @(posedge clk_sys) begin
    rst_pressed_d  <= rst_pressed;
    reset_btn_soft <= 1'b0;
    reset_btn_hard <= 1'b0;
    if (rst_pressed) begin
        if (rst_hold != 27'd56250000) rst_hold <= rst_hold + 1'b1;   // 2 s
        else if (!rst_hard_done) begin
            reset_btn_hard <= 1'b1;
            rst_hard_done  <= 1'b1;
        end
    end else begin
        if (rst_pressed_d && !rst_hard_done) reset_btn_soft <= 1'b1;
        rst_hold <= 0;
        rst_hard_done <= 1'b0;
    end
end

always @(posedge clk_sys) begin
    if (reset)
        joy_left <= 0;
    else 
    begin
        // USB gamepad and the DB9 joystick together. The Next's order is
        // MODE X Z Y START A C B U D L R: bit 4 (B) is the Kempston fire
        // button and bit 5 (C) the second fire. v1.3.2: DB9 pin 6 now goes
        // to B and pin 9 to C (v1.3.0/1 put pin 6 on A, which Kempston
        // games don't see and the Next's menus treat as another button).
        joy_left <= {
            4'b0000,          // 
            joystick0[7],              // START
            joystick0[4],              // A
            joystick0[6] | db9[5],     // C (fire 2: DB9 pin 9)
            joystick0[5] | db9[4],     // B (fire 1: DB9 pin 6, Kempston fire)
            joystick0[3] | db9[3],     // UP
            joystick0[2] | db9[2],     // DOWN
            joystick0[1] | db9[1],     // LEFT
            joystick0[0] | db9[0]      // RIGHT
        };
    end
end



// ESP UART bytes between the Next core and the FPGA Companion (both clk_sys)
wire [7:0] esp_out_count, esp_out_data, esp_in_free, esp_in_data;
wire       esp_out_strobe, esp_in_strobe;

zxnext_top zxnext_top
(
    .g_machine_id  (CFG_MACHINE_ID),
    .g_board_issue (CFG_BOARD_ISSUE),
    
    .CLK_28        (clk_sys),
    .CLK_14        (CLK_14),
    .CLK_7         (CLK_7),
    .cpu_cen(cpu_cen),
    .cpu_cep(cpu_cep),
    .cpu_cen_14(cpu_cen_14),
    .cpu_cep_14(cpu_cep_14),

    // .cpu_speed_set_enable (cpu_speed_set_enable),

    .SW_RESET      (next_reset | reset_btn_soft),
    .HW_RESET      (next_reset | reset_btn_hard),

    .CPU_SPEED_SW  (CFG_CPU_SPEED_SW),
    .CPU_SPEED     (cpu_speed),
    .CPU_WAIT      (RAM_A_WAIT),

    .RAM_A_ADDR    (RAM_A_ADDR),
    .RAM_A_REQ     (RAM_A_REQ),
    .RAM_A_REQ_LEVEL (RAM_A_REQ_LEVEL),
    .RAM_A_CYCLE     (RAM_A_CYCLE),
    .RAM_A_RD_n    (RAM_A_RD_n),
    .RAM_A_DO      (RAM_A_DI),
    .RAM_A_DI      (RAM_A_DO),
    .RAM_B_ADDR    (RAM_B_ADDR),
    .RAM_B_REQ     (RAM_B_REQ),
    .RAM_B_DI      (RAM_B_DO),

    .ps2_key       (ps2_key),
    .ps2_mouse     (ps2_mouse),
    .ps2_mouse_ext (ps2_mouse_ext),

    .usb_hid_keyboard (usb_hid_keyboard),

    .sd_cs0_n_o    (sdss0),
    .sd_cs1_n_o    (sdss1),
    .sd_sclk_o     (sdclk),
    .sd_mosi_o     (sdmosi),
    .sd_miso_i     (sdmiso),

    .audio_L       (aud_l),
    .audio_R       (aud_r),

    .o_HDMI_PIXEL   (hdmi_pixel_en),
    .o_HDMI_LOCK    (hdmi_lock),
    .o_zxn_audio_L  (zxn_audio_L),
    .o_zxn_audio_R  (zxn_audio_R),

    .ear_port_i    (tape_ear_s),  // tape input (port 0xFE bit 6)

    .joy_left      (joy_left),
    .joy_right     (joy_right),

    .uart_rx_i     (UART_RX),
    .uart_tx_o     (UART_TX),

    .esp_out_count_o  (esp_out_count),
    .esp_out_data_o   (esp_out_data),
    .esp_out_strobe_i (esp_out_strobe),
    .esp_in_free_o    (esp_in_free),
    .esp_in_data_i    (esp_in_data),
    .esp_in_strobe_i  (esp_in_strobe),
    .dbg_leds (dbg_leds),

    .i2c_scl_o     (i2c_scl_o),
    .i2c_sda_o     (i2c_sda_o),
    .i2c_sda_i     (i2c_sda_i),

    .RGB           ({rgb_r, rgb_g, rgb_b}),
    .RGB_VS_n      (VSync_n),
    .RGB_HS_n      (HSync_n),
    .RGB_VB_n      (VBlank_n),
    .RGB_HB_n      (HBlank_n),
    .RGB_NTSC      (ntsc),
    .center        (CFG_CENTER_IMAGE),
    .cpu_di_dbg (cpu_di_dbg),
    .button0(button0),
    .button1(button1),
    .kbd_rows_o(kbd_rows),
    .kbd_cols_i(kbd_col_s),
    .nmi_btn_i(nmi_pressed),
    .reset(machine_reset)
);

fpga_companion fpga_companion_inst
(
    .clk (clk_sys),
    .reset (next_reset),

    .m0s (m0s),

	.spi_sclk (spi_sclk), 
	.spi_csn (spi_csn), 
	.spi_dir (spi_dir),
	.spi_dat (spi_dat), 
	.spi_irqn (spi_irqn),
    
    .mouse_dx_zx     (companion_dx),
    .mouse_dy_zx     (companion_dy),
    .mouse_strobe_zx (companion_strobe),
    .mouse_btns_zx   (companion_btns),

	.keyboard (usb_hid_keyboard),
	.joystick0 (joystick0),

    .port_out_available (esp_out_count),
    .port_out_data      (esp_out_data),
    .port_out_strobe    (esp_out_strobe),
    .port_in_available  (esp_in_free),
    .port_in_data       (esp_in_data),
    .port_in_strobe     (esp_in_strobe),

    .rtc_set   (rtc_set),
    .rtc_year  (rtc_year),
    .rtc_month (rtc_month),
    .rtc_day   (rtc_day),
    .rtc_hour  (rtc_hour),
    .rtc_min   (rtc_min),
    .rtc_sec   (rtc_sec)
	// joystick0_console => joystick0_console,
	// joystick1 => joystick1,

    // ws2812_color =>  ws2812_color
);

// scandoubler scandoubler (
//     .clk_sys  (clk_sys),        // CLK_28
//     .reset    (next_reset),// next_reset
//     .hs_in    (~HSync_n),       // active HIGH!
//     .vs_in    (~VSync_n),       // active HIGH!
//     .r_in     (rgb_r),
//     .g_in     (rgb_g),
//     .b_in     (rgb_b),
//     .hblank_n (HBlank_n),
//     .vblank_n (VBlank_n),
//     .o_r      (lcd_r),
//     .o_g      (lcd_g),
//     .o_b      (lcd_b),
//     .o_hs     (lcd_hs),
//     .o_vs     (lcd_vs),
//     .o_de     (lcd_de)
// );
// assign lcd_dclk = clk_sys;


// Video signals (CLK_HDMI domain, from hdmi_frame)
wire        toHDMI_blank;
wire        toHDMI_hsync;
wire        toHDMI_vsync;
wire [8:0]  toHDMI_rgb;

// TMDS parallel outputs (CLK_HDMI domain, from hdmi)
wire [9:0]  hdmi_red;
wire [9:0]  hdmi_green;
wire [9:0]  hdmi_blue;

// HDMI configuration (576p 50Hz - CEA-861 mode 17/18)
// Values from original zxnext_top_issue5.vhd
wire [9:0] hdmi_hactive    = 10'd144;   // min_hactive
wire [9:0] hdmi_hsync_beg  = 10'd12;    // min_hsync
wire [9:0] hdmi_hsync_end  = 10'd75;    // max_hsync
wire [9:0] hdmi_hlast      = 10'd863;   // max_hc
wire [9:0] hdmi_vactive    = 10'd49;    // min_vactive
wire [9:0] hdmi_vsync_beg  = 10'd5;     // min_vsync
wire [9:0] hdmi_vsync_end  = 10'd9;     // max_vsync
wire [9:0] hdmi_vlast      = 10'd624;   // max_vc

// Scanlines disabled, audio always enabled
wire [1:0] hdmi_scanlines  = 2'b00;
wire       hdmi_audio_en   = 1'b1;



// hdmi_frame: re-times pre-scandoubler RGB (CLK_14) to 720x576p (CLK_HDMI)
// hdmi_frame hdmi_frame_inst (
//     .i_reset_async_n    (1'b1), //(hdmi_pll_lock),

//     .i_scanlines        (hdmi_scanlines),

//     .i_CLK_RGB          (CLK_14),
//     .i_CLK_RGB_EN       (hdmi_pixel_en),
//     .i_rgb_sync         (hdmi_lock),
//     .i_rgb              ({rgb_r, rgb_g, rgb_b}),               // 9-bit from zxnext_top

//     .i_CLK_HDMI         (clk_hdmi_pixel),

//     .o_blank            (toHDMI_blank),
//     .o_vsync_n          (toHDMI_vsync),
//     .o_hsync_n          (toHDMI_hsync),
//     .o_rgb              (toHDMI_rgb),

//     .i_HACTIVE          (hdmi_hactive),
//     .i_HSYNC_BEG        (hdmi_hsync_beg),
//     .i_HSYNC_END        (hdmi_hsync_end),
//     .i_HLAST            (hdmi_hlast),
//     .i_VACTIVE          (hdmi_vactive),
//     .i_VSYNC_BEG        (hdmi_vsync_beg),
//     .i_VSYNC_END        (hdmi_vsync_end),
//     .i_VLAST            (hdmi_vlast)
// );

hdmi_framer_gowin hdmi_framer_inst (
    // Write side (clk_sys domain) - same signals as scandoubler gets
    .clk_sys        (clk_sys),
    .reset          (next_reset),
    .hs_in          (~HSync_n),       // active HIGH (HSync_n is active-low from zxnext_top)
    .vs_in          (~VSync_n),       // active HIGH
    .hblank_n       (HBlank_n),       // already active-high "not blanking"
    .vblank_n       (VBlank_n),
    .rgb_in         ({rgb_r, rgb_g, rgb_b}),
    .mode_60 (ntsc),

    // Read side (clk_hdmi_pixel domain)
    .clk_hdmi_pixel (clk_hdmi_pixel),

    // HDMI output signals (to hdmi.vhd)
    .o_blank        (toHDMI_blank),
    .o_hsync        (toHDMI_hsync),
    .o_vsync        (toHDMI_vsync),
    .o_rgb          (toHDMI_rgb)
);

// HDMI audio level: the mixer output is unsigned with a large DC offset and
// was sent at x4, so HDMI sound was quiet. Centre it and apply x16.
wire [15:0] hdmi_pcm_l, hdmi_pcm_r;
audio_boost #(.GAIN_SHIFT(4)) audio_boost_inst (
    .clk    (clk_sys),
    .in_l   (zxn_audio_L),
    .in_r   (zxn_audio_R),
    .out_l  (hdmi_pcm_l),
    .out_r  (hdmi_pcm_r)
);

// hdmi: TMDS encoder + audio packet generator (Alexey Spirkov)
// RGB 3:3:3 expanded to 8:8:8 via pattern replication (as in original)
hdmi #(
    .FREQ   (28125000),
    .FS     (48000),
    .CTS    (28125),
    .N      (6144)
) hdmi_inst (
    .I_CLK_PIXEL        (clk_hdmi_pixel),

    .I_R                ({toHDMI_rgb[8:6], toHDMI_rgb[8:6], toHDMI_rgb[8:7]}),
    .I_G                ({toHDMI_rgb[5:3], toHDMI_rgb[5:3], toHDMI_rgb[5:4]}),
    .I_B                ({toHDMI_rgb[2:0], toHDMI_rgb[2:0], toHDMI_rgb[2:1]}),
    .I_BLANK            (toHDMI_blank),
    .I_HSYNC            (toHDMI_hsync),
    .I_VSYNC            (toHDMI_vsync),
    .I_576P_N           (1'b1),          // 0 = 50Hz (576p), 1 = 60Hz (480p)

    .I_AUDIO_ENABLE     (1'b1),
    .I_AUDIO_PCM_L      (hdmi_pcm_l),   // v1.3.2: DC removed, +12 dB (audio_boost.v)
    .I_AUDIO_PCM_R      (hdmi_pcm_r),

    .O_RED              (hdmi_red),
    .O_GREEN            (hdmi_green),
    .O_BLUE             (hdmi_blue)
);

hdmi_out_gowin hdmi_out_inst (
    .clk_pixel          (clk_hdmi_pixel),
    .clk_pixel_x5       (clk_hdmi_5x),
    .reset              (next_reset), // (~hdmi_pll_lock),

    .tmds_red           (hdmi_red),
    .tmds_green         (hdmi_green),
    .tmds_blue          (hdmi_blue),

    .tmds_clk_p         (O_tmds_clk_p),
    .tmds_clk_n         (O_tmds_clk_n),
    .tmds_data_p        (O_tmds_data_p),
    .tmds_data_n        (O_tmds_data_n)
);



// assign led[0] = ~req_during_reset;  // LED ON = były requesty podczas resetu
// assign led[1] = next_reset;          // LED ON = system w resecie

//assign led[0] = ~cpu_speed_set_enable;

// assign led[0] = ~dbg_leds[0];
// assign led[1] = ~dbg_leds[1];
 // assign led[0] =  ~RAM_B_REQ;
 // assign led[1] =  ~RAM_A_REQ;

// assign led[0] = ~SD_CS;
// assign led[1] = ~SD_SCK;
// v1.3.1: the onboard LED port went away in v1.3.0 (pins 15-20 are keyboard
// and joystick now) but these assignments stayed, which stops synthesis.
// The case board's FPGA LED (pin 55) shows SD card activity instead,
// stretched to about 40 ms so single accesses are visible.
reg [19:0] sd_led_cnt = 20'd0;
always @(posedge clk_sys) begin
    if (!SD_CS) sd_led_cnt <= 20'hfffff;
    else if (sd_led_cnt != 20'd0) sd_led_cnt <= sd_led_cnt - 1'b1;
end
assign led_fpga = (sd_led_cnt != 20'd0);
endmodule
