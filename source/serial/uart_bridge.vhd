-- NextNano Pico shield: ESP UART bridge to the FPGA Companion
--
-- Replaces the Next's two serial UARTs (serial/uart.vhd), which NextNano
-- leaves out for space. It presents the same CPU registers as the Next UART:
--
--   0x143B  read : next received byte (0 if none), pops it
--           write: prescaler LSB (stored, has no effect)
--   0x153B  read : selected UART (bit 6) and prescaler MSB
--           write: bit 6 selects UART 0 (ESP) or 1 (Pi), bit 4 writes MSB
--   0x163B  read/write: framing register (bit 7 = reset FIFOs)
--   0x133B  read : status, write: byte to send
--
-- UART 0 (ESP) does not drive a serial line. Its bytes go straight to the
-- FPGA Companion's port 0 (sysctrl command 7) and bytes from the companion
-- land in the receive FIFO, so the baud rate does not matter. UART 1 (Pi)
-- has nothing connected: it reads as idle with an empty transmitter.
--
-- Everything runs in the i_CLK (28 MHz) domain, which is also the clock of
-- the companion interface.
--
-- Both FIFOs live in block RAM with a registered read port, to keep logic and
-- routing out of an already full GW2AR-18. The registered head byte settles
-- two clocks after any pointer change, far quicker than the next Z80 I/O
-- cycle or SPI byte can ask for it.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity uart_bridge is
   generic
   (
      TX_DEPTH_BITS        : positive := 6;   -- 64 bytes Next -> companion
      RX_DEPTH_BITS        : positive := 8    -- 256 bytes companion -> Next
   );
   port
   (
      i_CLK                : in std_logic;
      i_reset              : in std_logic;
      i_reset_hard         : in std_logic;

      i_uart_reg           : in std_logic_vector(1 downto 0);  -- 00 = Rx, 01 = select, 10 = frame, 11 = tx

      i_uart_rd            : in std_logic;
      o_cpu_d              : out std_logic_vector(7 downto 0);

      i_uart_wr            : in std_logic;
      i_cpu_d              : in std_logic_vector(7 downto 0);

      -- interrupt sources, as the original UART provides them
      o_Rx_0_avail         : out std_logic;
      o_Rx_0_near_full     : out std_logic;
      o_Tx_0_empty         : out std_logic;

      -- FPGA Companion port 0, same clock
      o_port_out_count     : out std_logic_vector(7 downto 0);  -- bytes waiting for the companion (max 255)
      o_port_out_data      : out std_logic_vector(7 downto 0);  -- oldest waiting byte
      i_port_out_strobe    : in std_logic;                      -- companion took that byte

      o_port_in_free       : out std_logic_vector(7 downto 0);  -- free space for the companion (max 255)
      i_port_in_data       : in std_logic_vector(7 downto 0);
      i_port_in_strobe     : in std_logic                       -- companion delivers a byte
   );
end entity;

architecture rtl of uart_bridge is

   constant TX_DEPTH : natural := 2**TX_DEPTH_BITS;
   constant RX_DEPTH : natural := 2**RX_DEPTH_BITS;

   type tx_mem_t is array(0 to TX_DEPTH-1) of std_logic_vector(7 downto 0);
   type rx_mem_t is array(0 to RX_DEPTH-1) of std_logic_vector(7 downto 0);

   signal tx_mem              : tx_mem_t;
   signal rx_mem              : rx_mem_t;

   attribute syn_ramstyle : string;
   attribute syn_ramstyle of tx_mem : signal is "block_ram";
   attribute syn_ramstyle of rx_mem : signal is "block_ram";

   signal tx_head             : std_logic_vector(7 downto 0) := (others => '0');
   signal rx_head             : std_logic_vector(7 downto 0) := (others => '0');

   signal tx_wr_ptr           : unsigned(TX_DEPTH_BITS-1 downto 0) := (others => '0');
   signal tx_rd_ptr           : unsigned(TX_DEPTH_BITS-1 downto 0) := (others => '0');
   signal tx_count            : unsigned(TX_DEPTH_BITS downto 0) := (others => '0');

   signal rx_wr_ptr           : unsigned(RX_DEPTH_BITS-1 downto 0) := (others => '0');
   signal rx_rd_ptr           : unsigned(RX_DEPTH_BITS-1 downto 0) := (others => '0');
   signal rx_count            : unsigned(RX_DEPTH_BITS downto 0) := (others => '0');

   signal uart_select_r       : std_logic := '0';
   signal uart0_prescalar_msb : std_logic_vector(2 downto 0) := (others => '0');
   signal uart1_prescalar_msb : std_logic_vector(2 downto 0) := (others => '0');
   signal uart0_framing_r     : std_logic_vector(7 downto 0) := X"18";
   signal uart1_framing_r     : std_logic_vector(7 downto 0) := X"18";

   signal rd_d                : std_logic := '0';
   signal wr_d                : std_logic := '0';

   signal fifo_reset          : std_logic;

   signal tx_empty            : std_logic;
   signal tx_full             : std_logic;
   signal rx_avail            : std_logic;
   signal rx_full             : std_logic;
   signal rx_near_full        : std_logic;

   signal tx_push             : std_logic;
   signal tx_pop              : std_logic;
   signal rx_push             : std_logic;
   signal rx_pop              : std_logic;

begin

   fifo_reset   <= i_reset or uart0_framing_r(7);

   tx_empty     <= '1' when tx_count = 0 else '0';
   tx_full      <= '1' when tx_count = TX_DEPTH else '0';
   rx_avail     <= '0' when rx_count = 0 else '1';
   rx_full      <= '1' when rx_count = RX_DEPTH else '0';
   rx_near_full <= '1' when rx_count >= (RX_DEPTH*3)/4 else '0';

   -- CPU strobes are levels that last the whole I/O cycle. Like the original
   -- UART, a write acts on its first cycle and a read pops on its last.
   tx_push <= '1' when i_uart_wr = '1' and wr_d = '0' and i_uart_reg = "11" and uart_select_r = '0' and tx_full = '0' else '0';
   rx_pop  <= '1' when rd_d = '1' and i_uart_rd = '0' and i_uart_reg = "00" and uart_select_r = '0' and rx_avail = '1' else '0';

   tx_pop  <= i_port_out_strobe and not tx_empty;
   rx_push <= i_port_in_strobe and not rx_full;

   process (i_CLK)
   begin
      if rising_edge(i_CLK) then
         rd_d <= i_uart_rd;
         wr_d <= i_uart_wr;
      end if;
   end process;

   -- registers

   process (i_CLK)
   begin
      if rising_edge(i_CLK) then
         if i_reset_hard = '1' then
            uart0_framing_r <= X"18";
            uart1_framing_r <= X"18";
            uart0_prescalar_msb <= (others => '0');
            uart1_prescalar_msb <= (others => '0');
            uart_select_r <= '0';
         elsif i_reset = '1' then
            uart_select_r <= '0';
         elsif i_uart_wr = '1' and wr_d = '0' then
            case i_uart_reg is
               when "01" =>
                  uart_select_r <= i_cpu_d(6);
                  if i_cpu_d(4) = '1' then
                     if i_cpu_d(6) = '0' then
                        uart0_prescalar_msb <= i_cpu_d(2 downto 0);
                     else
                        uart1_prescalar_msb <= i_cpu_d(2 downto 0);
                     end if;
                  end if;
               when "10" =>
                  if uart_select_r = '0' then
                     uart0_framing_r <= i_cpu_d;
                  else
                     uart1_framing_r <= i_cpu_d;
                  end if;
               when others =>
                  null;   -- prescaler LSB and Tx data need no register here
            end case;
         end if;
      end if;
   end process;

   -- Next -> companion FIFO (distributed RAM, asynchronous read)

   process (i_CLK)
   begin
      if rising_edge(i_CLK) then
         if tx_push = '1' then
            tx_mem(to_integer(tx_wr_ptr)) <= i_cpu_d;
         end if;
         tx_head <= tx_mem(to_integer(tx_rd_ptr));
         if fifo_reset = '1' then
            tx_wr_ptr <= (others => '0');
            tx_rd_ptr <= (others => '0');
            tx_count  <= (others => '0');
         else
            if tx_push = '1' then
               tx_wr_ptr <= tx_wr_ptr + 1;
            end if;
            if tx_pop = '1' then
               tx_rd_ptr <= tx_rd_ptr + 1;
            end if;
            if tx_push = '1' and tx_pop = '0' then
               tx_count <= tx_count + 1;
            elsif tx_push = '0' and tx_pop = '1' then
               tx_count <= tx_count - 1;
            end if;
         end if;
      end if;
   end process;

   o_port_out_data  <= tx_head;
   o_port_out_count <= std_logic_vector(resize(tx_count, 8)) when tx_count < 255 else X"FF";

   -- companion -> Next FIFO

   process (i_CLK)
   begin
      if rising_edge(i_CLK) then
         if rx_push = '1' then
            rx_mem(to_integer(rx_wr_ptr)) <= i_port_in_data;
         end if;
         rx_head <= rx_mem(to_integer(rx_rd_ptr));
         if fifo_reset = '1' then
            rx_wr_ptr <= (others => '0');
            rx_rd_ptr <= (others => '0');
            rx_count  <= (others => '0');
         else
            if rx_push = '1' then
               rx_wr_ptr <= rx_wr_ptr + 1;
            end if;
            if rx_pop = '1' then
               rx_rd_ptr <= rx_rd_ptr + 1;
            end if;
            if rx_push = '1' and rx_pop = '0' then
               rx_count <= rx_count + 1;
            elsif rx_push = '0' and rx_pop = '1' then
               rx_count <= rx_count - 1;
            end if;
         end if;
      end if;
   end process;

   process (rx_count)
      variable free : unsigned(RX_DEPTH_BITS downto 0);
   begin
      free := to_unsigned(RX_DEPTH, RX_DEPTH_BITS+1) - rx_count;
      if free > 255 then
         o_port_in_free <= X"FF";
      else
         o_port_in_free <= std_logic_vector(resize(free, 8));
      end if;
   end process;

   -- CPU reads

   process (uart_select_r, i_uart_reg, rx_avail, rx_head, uart0_prescalar_msb, uart1_prescalar_msb,
            uart0_framing_r, uart1_framing_r, tx_empty, tx_full, rx_near_full)
   begin
      if uart_select_r = '0' then
         case i_uart_reg is
            when "00" =>
               if rx_avail = '1' then
                  o_cpu_d <= rx_head;
               else
                  o_cpu_d <= (others => '0');
               end if;
            when "01" =>
               o_cpu_d <= "00000" & uart0_prescalar_msb;
            when "10" =>
               o_cpu_d <= uart0_framing_r;
            when others =>
               -- break, framing error, 9th bit, tx empty, rx near full, overflow, tx full, rx available
               o_cpu_d <= "000" & tx_empty & rx_near_full & '0' & tx_full & rx_avail;
         end case;
      else
         case i_uart_reg is
            when "00" =>
               o_cpu_d <= (others => '0');
            when "01" =>
               o_cpu_d <= "01000" & uart1_prescalar_msb;
            when "10" =>
               o_cpu_d <= uart1_framing_r;
            when others =>
               o_cpu_d <= "00010000";   -- Pi UART: nothing received, transmitter empty
         end case;
      end if;
   end process;

   -- interrupt sources

   process (i_CLK)
   begin
      if rising_edge(i_CLK) then
         o_Rx_0_avail     <= rx_avail;
         o_Rx_0_near_full <= rx_near_full;
         o_Tx_0_empty     <= tx_empty;
      end if;
   end process;

end architecture;
