-- nmi_keys.vhd - NMI button combinations for the membrane keyboard (v1.3.4)
--
-- As on a ZX Spectrum Next: hold NMI and press 8 to step the CPU speed
-- (3.5 -> 7 -> 14 -> 28 -> 3.5 MHz, like F8 on a USB keyboard). NMI pressed
-- and let go on its own is the normal NMI (F9). It therefore acts when the
-- button is released, not when it is pressed. Membrane keys are hidden from
-- the running program while NMI is held and until the 8 is let go.
library ieee;
use ieee.std_logic_1164.all;

entity nmi_keys is
   port (
      i_CLK       : in  std_logic;
      i_CLK_EN    : in  std_logic;                      -- membrane scan enable
      i_reset     : in  std_logic;
      i_nmi       : in  std_logic;                      -- debounced, 1 = pressed
      i_rows      : in  std_logic_vector(7 downto 0);   -- rows being driven, 0 = active
      i_cols      : in  std_logic_vector(4 downto 0);   -- raw columns, 0 = pressed
      o_f9        : out std_logic;                      -- one clock: plain NMI
      o_f8        : out std_logic;                      -- one clock: step CPU speed
      o_hide_keys : out std_logic
   );
end entity;

architecture rtl of nmi_keys is
   signal key8, key8_d : std_logic := '0';
   signal low_cnt      : integer range 0 to 7 := 0;
   signal nmi_d, used  : std_logic := '0';
begin
   process (i_CLK)
   begin
      if rising_edge(i_CLK) then
         o_f9 <= '0';
         o_f8 <= '0';
         if i_reset = '1' then
            key8 <= '0'; key8_d <= '0'; low_cnt <= 0;
            nmi_d <= '0'; used <= '0';
         else
            -- key 8 is row A12, column D2; debounced over 8 scans
            if i_CLK_EN = '1' and i_rows(4) = '0' then
               if (not i_cols(2)) = key8 then
                  low_cnt <= 0;
               elsif low_cnt = 7 then
                  key8 <= not i_cols(2);
                  low_cnt <= 0;
               else
                  low_cnt <= low_cnt + 1;
               end if;
            end if;
            key8_d <= key8;
            nmi_d  <= i_nmi;

            if i_nmi = '1' and key8 = '1' and key8_d = '0' then
               o_f8 <= '1';
               used <= '1';
            elsif i_nmi = '0' and nmi_d = '1' and used = '0' then
               o_f9 <= '1';
            elsif i_nmi = '0' and key8 = '0' then
               used <= '0';
            end if;
         end if;
      end if;
   end process;

   o_hide_keys <= i_nmi or used;
end architecture;
