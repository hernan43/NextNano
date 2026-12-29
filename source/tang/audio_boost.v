// audio_boost.v - HDMI audio level for NextNano (v1.3.2)
//
// The Next's mixer output is unsigned, 0..8191 (normally 0..5998), and was
// sent to HDMI as an unsigned value shifted left by 2. That leaves a large DC
// offset and uses only a small part of the 16-bit range: the beeper peaks
// around -30 dBFS, so HDMI sound is much quieter than other sources.
//
// Per channel, at 48 kHz:
//  1. DC blocker (first-order high-pass, about 7.5 Hz): the signal is centred
//     on zero, so all of the signed range is usable.
//  2. Gain of 2^GAIN_SHIFT on the 13-bit level (the old path was x4), with
//     saturation instead of wrap-around.
// GAIN_SHIFT 4 (x16) is 12 dB louder than v1.3.1; 3 is +6 dB, 5 is +18 dB.
module audio_boost #(
    parameter integer GAIN_SHIFT = 4,
    parameter integer CLK_HZ     = 28125000,
    parameter integer FS         = 48000
) (
    input  wire        clk,
    input  wire [12:0] in_l,      // unsigned mixer output
    input  wire [12:0] in_r,
    output reg  [15:0] out_l = 16'd0,   // signed PCM for HDMI
    output reg  [15:0] out_r = 16'd0
);

    // 48 kHz sample tick
    localparam integer DIV = (CLK_HZ + FS / 2) / FS;
    reg [11:0] div = 12'd0;
    reg        tick = 1'b0, tick_d = 1'b0;
    always @(posedge clk) begin
        tick   <= (div == DIV - 1);
        div    <= (div == DIV - 1) ? 12'd0 : div + 1'b1;
        tick_d <= tick;
    end

    // y[n] = x[n] - x[n-1] + y[n-1] - y[n-1]/1024, y kept with 8 fraction bits
    reg  [12:0]        xl_prev = 13'd0, xr_prev = 13'd0;
    reg  signed [14:0] dl = 15'sd0, dr = 15'sd0;            // x[n] - x[n-1]
    reg  signed [25:0] accl = 26'sd0, accr = 26'sd0;        // y * 256

    always @(posedge clk) begin
        if (tick) begin                                      // stage 1: difference
            dl <= $signed({2'b00, in_l}) - $signed({2'b00, xl_prev});
            dr <= $signed({2'b00, in_r}) - $signed({2'b00, xr_prev});
            xl_prev <= in_l;
            xr_prev <= in_r;
        end
        if (tick_d) begin                                    // stage 2: integrate
            accl <= accl + ($signed(dl) <<< 8) - (accl >>> 10);
            accr <= accr + ($signed(dr) <<< 8) - (accr >>> 10);
        end
    end

    // gain and saturation to 16-bit signed
    function [15:0] sat16;
        input signed [25:0] acc;
        reg signed [31:0] v;
        begin
            v = ($signed(acc) >>> 8) <<< GAIN_SHIFT;         // y * 2^GAIN_SHIFT
            if (v > 32'sd32767)       sat16 = 16'h7fff;
            else if (v < -32'sd32768) sat16 = 16'h8000;
            else                      sat16 = v[15:0];
        end
    endfunction

    always @(posedge clk) begin
        out_l <= sat16(accl);
        out_r <= sat16(accr);
    end

endmodule
