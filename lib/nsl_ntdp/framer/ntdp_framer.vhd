library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_ntdp;
use nsl_data.bytestream.all;
use nsl_data.crc.all;
use nsl_ntdp.ntdp.all;

entity ntdp_framer is
  port(
    clock_i   : in std_ulogic;
    reset_n_i : in std_ulogic;

    frame_i : in frame_t;
    valid_i : in std_ulogic;
    ready_o : out std_ulogic;

    byte_o  : out byte;
    last_o  : out std_ulogic;
    valid_o : out std_ulogic;
    ready_i : in std_ulogic
    );
end entity;

architecture beh of ntdp_framer is

  type regs_t is
  record
    -- Bytes left to send, including the one on byte_o. 0 = idle.
    left : natural range 0 to frame_size_c;
    shreg : frame_payload_t;
    crc : crc_state_t;
  end record;

  signal r, rin : regs_t;

begin

  regs : process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.left <= 0;
    end if;
  end process;

  transition : process(r, frame_i, valid_i, ready_i) is
    variable crc : crc_state_t;
  begin
    rin <= r;

    if r.left = 0 then
      if valid_i = '1' then
        rin.shreg <= pack_payload(frame_i);
        rin.crc <= crc_init(crc_params_c);
        rin.left <= frame_size_c;
      end if;
    elsif ready_i = '1' then
      rin.left <= r.left - 1;
      rin.shreg <= shift_left(r.shreg);

      if r.left > crc_size_c then
        crc := crc_update(crc_params_c, r.crc, r.shreg(0));
        rin.crc <= crc;
        if r.left = crc_size_c + 1 then
          -- Last payload byte leaves, CRC bytes follow.
          rin.shreg(0 to crc_size_c-1) <= crc_spill(crc_params_c, crc);
        end if;
      end if;
    end if;
  end process;

  ready_o <= '1' when r.left = 0 else '0';
  valid_o <= '1' when r.left /= 0 else '0';
  last_o <= '1' when r.left = 1 else '0';
  byte_o <= r.shreg(0);

end architecture;
