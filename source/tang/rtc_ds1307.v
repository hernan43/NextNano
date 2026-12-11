/*
  rtc_ds1307.v

  DS1307 real time clock emulation on the Spectrum Next's I2C bus
  (ports 0x103B SCL / 0x113B SDA, device address 0x68).

  The Tang Nano 20K has no RTC chip. This module answers like one so that
  NextZXOS (RTC.SYS), .date, .time and nxtp work. FPGA-Companion sets the
  time from NTP through its SPI time command (sysctrl CMD 10); after that
  the clock runs on its own. The Next can also set it over I2C as usual.

  Registers 0-6 hold the time in BCD (24 hour mode), 7 is the control
  register, 8-63 are RAM. RTC.SYS accepts the time only if RAM bytes
  0x3E/0x3F hold the signature "ZX"; setting the time from the companion
  writes it.

  The I2C master (the Z80 bit-banging ports 0x103B/0x113B) runs on the same
  clock as this module, so its outputs need no synchronizers. Both lines are
  open drain: 1 = released, 0 = pulled low. The core's SDA input must be fed
  the wired-AND of the master's SDA and sda_out.
*/

module rtc_ds1307 #(
  parameter CLK_HZ = 28125000
) (
  input             clk,

  // I2C bus, 1 = released
  input             scl_in,     // master SCL
  input             sda_in,     // master SDA
  output reg        sda_out,    // 0 = pull SDA low

  // time from the companion, binary as sent by FPGA-Companion's sys_set_time()
  input             set,        // one clock pulse
  input [7:0]       set_year,   // years since 1900
  input [7:0]       set_month,  // 0..11
  input [7:0]       set_day,    // bits 4:0 day of month 1..31, bits 7:5 day of week 0..6 (0 = Sunday)
  input [7:0]       set_hour,   // 0..23
  input [7:0]       set_min,    // 0..59
  input [7:0]       set_sec     // 0..59
);

initial sda_out = 1'b1;

// ---------------------------------------------------------------------------
// clock registers (BCD)

reg       ch    = 1'b1;     // clock halt until the time has been set
reg [6:0] sec   = 7'h00;
reg [6:0] min   = 7'h00;
reg [5:0] hour  = 6'h00;
reg [2:0] dow   = 3'd1;
reg [5:0] date  = 6'h01;
reg [4:0] month = 5'h01;
reg [7:0] year  = 8'h00;
reg [7:0] ctrl  = 8'h00;

// RAM 0x08..0x3F
reg [7:0] ram [0:63];
integer k;
initial for(k=0;k<64;k=k+1) ram[k] = 8'h00;

// ---------------------------------------------------------------------------
// helpers

function [7:0] bcd_inc(input [7:0] v);
  bcd_inc = (v[3:0] == 4'd9) ? { v[7:4] + 4'd1, 4'd0 } : v + 8'd1;
endfunction

// binary 0..99 to BCD
function [7:0] bin2bcd(input [6:0] v);
  reg [3:0] t;
  reg [6:0] u;
  begin
    t = (v >= 7'd90) ? 4'd9 : (v >= 7'd80) ? 4'd8 : (v >= 7'd70) ? 4'd7 :
        (v >= 7'd60) ? 4'd6 : (v >= 7'd50) ? 4'd5 : (v >= 7'd40) ? 4'd4 :
        (v >= 7'd30) ? 4'd3 : (v >= 7'd20) ? 4'd2 : (v >= 7'd10) ? 4'd1 : 4'd0;
    u = v - t * 7'd10;
    bin2bcd = { t, u[3:0] };
  end
endfunction

// last day of the month in BCD
wire leap = year[4] ? (year[3:0] == 4'd2 || year[3:0] == 4'd6)
                    : (year[3:0] == 4'd0 || year[3:0] == 4'd4 || year[3:0] == 4'd8);
wire [5:0] month_days =
  (month == 5'h02) ? (leap ? 6'h29 : 6'h28) :
  (month == 5'h04 || month == 5'h06 || month == 5'h09 || month == 5'h11) ? 6'h30 : 6'h31;

// ---------------------------------------------------------------------------
// one second tick

reg [24:0] prescaler = 25'd0;
wire tick = (prescaler == CLK_HZ - 1);

// ---------------------------------------------------------------------------
// I2C slave

reg scl_d = 1'b1, sda_d = 1'b1;
wire scl_rise = scl_in & ~scl_d;
wire scl_fall = ~scl_in & scl_d;
wire start = scl_in & scl_d & sda_d & ~sda_in;
wire stop  = scl_in & scl_d & ~sda_d & sda_in;

localparam S_IDLE = 3'd0, S_ADDR = 3'd1, S_REG = 3'd2, S_WRITE = 3'd3, S_READ = 3'd4;
reg [2:0] st = S_IDLE;
reg [3:0] bitc;
reg [7:0] sh;           // receive shift register
reg [7:0] tx;           // transmit shift register
reg       ack_phase;    // we are driving the ACK bit
reg       rd_mode;      // R/W bit of the address byte
reg       more;         // master acknowledged, send another byte
reg [5:0] ptr = 6'd0;   // register pointer

// register read
reg [7:0] rdata;
always @(*) begin
  case(ptr)
    6'd0:    rdata = { ch, sec };
    6'd1:    rdata = { 1'b0, min };
    6'd2:    rdata = { 2'b00, hour };     // bit 6 = 0: 24 hour mode
    6'd3:    rdata = { 5'b00000, dow };
    6'd4:    rdata = { 2'b00, date };
    6'd5:    rdata = { 3'b000, month };
    6'd6:    rdata = year;
    6'd7:    rdata = ctrl;
    default: rdata = ram[ptr];
  endcase
end

// a register write from I2C, applied in the clock process below
reg       i2c_wr;
reg [5:0] i2c_wr_addr;
reg [7:0] i2c_wr_data;

always @(posedge clk) begin
  scl_d <= scl_in;
  sda_d <= sda_in;
  i2c_wr <= 1'b0;

  if(start) begin
    st <= S_ADDR;
    bitc <= 4'd0;
    ack_phase <= 1'b0;
    sda_out <= 1'b1;
  end else if(stop) begin
    st <= S_IDLE;
    sda_out <= 1'b1;
  end else if(st == S_ADDR || st == S_REG || st == S_WRITE) begin
    // receiving: sample on the rising edge, answer on the falling edge
    if(scl_rise && !ack_phase) begin
      sh <= { sh[6:0], sda_in };
      bitc <= bitc + 4'd1;
    end
    if(scl_fall) begin
      if(ack_phase) begin
        // end of our ACK bit
        ack_phase <= 1'b0;
        sda_out <= 1'b1;
        if(st == S_ADDR) begin
          if(rd_mode) begin
            // first byte of a read
            st <= S_READ;
            sda_out <= rdata[7];
            tx <= { rdata[6:0], 1'b0 };
            ptr <= ptr + 6'd1;
            bitc <= 4'd1;
          end else
            st <= S_REG;
        end else if(st == S_REG)
          st <= S_WRITE;
      end else if(bitc == 4'd8) begin
        bitc <= 4'd0;
        if(st == S_ADDR) begin
          if(sh[7:1] == 7'h68) begin
            rd_mode <= sh[0];
            ack_phase <= 1'b1;
            sda_out <= 1'b0;
          end else
            st <= S_IDLE;           // another device
        end else if(st == S_REG) begin
          ptr <= sh[5:0];
          ack_phase <= 1'b1;
          sda_out <= 1'b0;
        end else begin
          i2c_wr <= 1'b1;
          i2c_wr_addr <= ptr;
          i2c_wr_data <= sh;
          ptr <= ptr + 6'd1;
          ack_phase <= 1'b1;
          sda_out <= 1'b0;
        end
      end
    end
  end else if(st == S_READ) begin
    if(scl_fall) begin
      if(bitc < 4'd8) begin
        sda_out <= tx[7];
        tx <= { tx[6:0], 1'b0 };
        bitc <= bitc + 4'd1;
      end else if(bitc == 4'd8) begin
        sda_out <= 1'b1;            // release for the master's ACK
        bitc <= 4'd9;
      end else if(more) begin
        // master acknowledged: next byte
        sda_out <= rdata[7];
        tx <= { rdata[6:0], 1'b0 };
        ptr <= ptr + 6'd1;
        bitc <= 4'd1;
      end else
        st <= S_IDLE;               // NACK, wait for STOP
    end
    if(scl_rise && bitc == 4'd9)
      more <= ~sda_in;
  end
end

// ---------------------------------------------------------------------------
// time keeping, writes from I2C and from the companion

reg [3:0] set_step = 4'd0;   // 0 = idle, 1..9 = loading the companion's time
reg [7:0] set_bcd;
reg [6:0] set_bin;

always @(*) begin
  case(set_step)
    4'd1:    set_bin = (set_year >= 8'd100) ? set_year - 8'd100 : set_year[6:0];
    4'd2:    set_bin = set_month[6:0] + 7'd1;
    4'd3:    set_bin = { 2'b00, set_day[4:0] };
    4'd4:    set_bin = set_hour[6:0];
    4'd5:    set_bin = set_min[6:0];
    default: set_bin = set_sec[6:0];
  endcase
  set_bcd = bin2bcd(set_bin);
end

always @(posedge clk) begin
  prescaler <= tick ? 25'd0 : prescaler + 25'd1;

  if(set) set_step <= 4'd1;

  if(set_step != 4'd0) begin
    // load the companion's time one field per clock
    case(set_step)
      4'd1: year  <= set_bcd;
      4'd2: month <= set_bcd[4:0];
      4'd3: begin date <= set_bcd[5:0]; dow <= set_day[7:5] + 3'd1; end
      4'd4: hour  <= set_bcd[5:0];
      4'd5: min   <= set_bcd[6:0];
      4'd6: begin sec <= set_bcd[6:0]; ch <= 1'b0; prescaler <= 25'd0; end
      4'd7: ram[6'h3E] <= "Z";
      4'd8: ram[6'h3F] <= "X";
      default: ;
    endcase
    set_step <= (set_step == 4'd8) ? 4'd0 : set_step + 4'd1;
  end else if(i2c_wr) begin
    case(i2c_wr_addr)
      6'd0: begin ch <= i2c_wr_data[7]; sec <= i2c_wr_data[6:0]; prescaler <= 25'd0; end
      6'd1: min   <= i2c_wr_data[6:0];
      6'd2: hour  <= i2c_wr_data[5:0];
      6'd3: dow   <= i2c_wr_data[2:0];
      6'd4: date  <= i2c_wr_data[5:0];
      6'd5: month <= i2c_wr_data[4:0];
      6'd6: year  <= i2c_wr_data;
      6'd7: ctrl  <= i2c_wr_data;
      default: ram[i2c_wr_addr] <= i2c_wr_data;
    endcase
  end else if(tick && !ch) begin
    // count one second
    if(sec != 7'h59) sec <= bcd_inc({ 1'b0, sec });
    else begin
      sec <= 7'h00;
      if(min != 7'h59) min <= bcd_inc({ 1'b0, min });
      else begin
        min <= 7'h00;
        if(hour != 6'h23) hour <= bcd_inc({ 2'b00, hour });
        else begin
          hour <= 6'h00;
          dow <= (dow == 3'd7) ? 3'd1 : dow + 3'd1;
          if(date != month_days) date <= bcd_inc({ 2'b00, date });
          else begin
            date <= 6'h01;
            if(month != 5'h12) month <= bcd_inc({ 3'b000, month });
            else begin
              month <= 5'h01;
              year <= (year == 8'h99) ? 8'h00 : bcd_inc(year);
            end
          end
        end
      end
    end
  end
end

endmodule
