/*
    mcu_spi.v
 
    SPI version of MCU interface 
*/

module mcu_spi (
  input        clk,
  input        reset,

  // SPI interface to MCU
  input        spi_io_ss,
  input        spi_io_clk,
  input        spi_io_din,
  output reg   spi_io_dout,

  // byte interface to the various core components
  output       mcu_sys_strobe, // byte strobe for system control target  
  output       mcu_hid_strobe, // byte strobe for HID target  
  output       mcu_osd_strobe, // byte strobe for OSD target
  output       mcu_sdc_strobe, // byte strobe for SD card target
  output reg   mcu_start,
  input  [7:0] mcu_sys_din,
  input  [7:0] mcu_hid_din,
  input  [7:0] mcu_osd_din,
  input  [7:0] mcu_sdc_din,
  output [7:0] mcu_dout
);
   
// SPI runs in MODE1 
// -> idle state of data is low
// -> data is setup on rising clock edge
// -> data is read on falling clock edge

// Track byte position in the SPI clock domain, before the Pico releases CS.
reg [2:0] spi_bit_index = 3'd0;
reg [1:0] spi_byte_index = 2'd0;

always @(negedge spi_io_clk or posedge spi_io_ss) begin
    if (spi_io_ss) begin
        spi_bit_index <= 3'd0;
        spi_byte_index <= 2'd0;
    end else begin
        spi_bit_index <= spi_bit_index + 3'd1;
        if (spi_bit_index == 3'd7 && spi_byte_index < 2'd2)
            spi_byte_index <= spi_byte_index + 2'd1;
    end
end

reg [6:0] spi_shift_in;
reg [7:0] spi_data_in;
reg [1:0] spi_received_index;
reg spi_byte_toggle = 1'b0;

// Keep the completed byte and its position stable until another byte arrives.
always @(negedge spi_io_clk) begin
    if (!spi_io_ss) begin
        spi_shift_in <= {spi_shift_in[5:0], spi_io_din};
        if (spi_bit_index == 3'd7) begin
            spi_data_in <= {spi_shift_in, spi_io_din};
            spi_received_index <= spi_byte_index;
            spi_byte_toggle <= ~spi_byte_toggle;
        end
    end
end

reg spi_toggle_meta = 1'b0;
reg spi_toggle_sync = 1'b0;
reg spi_toggle_seen = 1'b0;
reg spi_in_strobe;
reg [7:0] spi_target;
reg [7:0] spi_in_data;

assign mcu_sys_strobe = spi_in_strobe && spi_target == 8'd0;
assign mcu_hid_strobe = spi_in_strobe && spi_target == 8'd1;
assign mcu_osd_strobe = spi_in_strobe && spi_target == 8'd2;
assign mcu_sdc_strobe = spi_in_strobe && spi_target == 8'd3;
assign mcu_dout = spi_in_data;

always @(posedge clk) begin
    spi_toggle_meta <= spi_byte_toggle;
    spi_toggle_sync <= spi_toggle_meta;
    spi_toggle_seen <= spi_toggle_sync;
    spi_in_strobe <= 1'b0;
    if (reset) begin
        spi_target <= 8'd0;
        mcu_start <= 1'b0;
        spi_in_data <= 8'd0;
    end else if (spi_toggle_sync != spi_toggle_seen) begin
        if (spi_received_index == 2'd0) begin
            spi_target <= spi_data_in;
        end else begin
            spi_in_strobe <= 1'b1;
            mcu_start <= spi_received_index == 2'd1;
            spi_in_data <= spi_data_in;
        end
    end
end

wire [7:0] in_byte = 
	   (spi_target == 8'd0)?mcu_sys_din:
	   (spi_target == 8'd1)?mcu_hid_din:
	   (spi_target == 8'd2)?mcu_osd_din:
	   (spi_target == 8'd3)?mcu_sdc_din:
	   8'h00;   
   
// setup data on rising edge of spi clock
always @(posedge spi_io_clk or posedge spi_io_ss) begin
    if(spi_io_ss) begin
       spi_io_dout <= 1'b0; // bl616 EN_CHIP fix
    end else begin
       spi_io_dout <= in_byte[~spi_bit_index];
    end
end

endmodule // osd_u8g2