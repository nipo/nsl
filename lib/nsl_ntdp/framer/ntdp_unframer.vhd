library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_ntdp;
use nsl_data.bytestream.all;
use nsl_data.crc.all;
use nsl_ntdp.ntdp.all;

entity ntdp_unframer is
  port(
    clock_i   : in std_ulogic;
    reset_n_i : in std_ulogic;

    byte_i  : in byte;
    first_i : in std_ulogic;
    valid_i : in std_ulogic;

    frame_o : out frame_t;
    valid_o : out std_ulogic;
    error_o : out std_ulogic
    );
end entity;

architecture beh of ntdp_unframer is

  type regs_t is
  record
    -- Bytes still expected in the current frame. 0 = not in a frame.
    left : natural range 0 to frame_size_c;
    shreg : frame_payload_t;
    crc : crc_state_t;
    -- Frame complete, check pending.
    check : boolean;

    frame : frame_t;
    valid, error : std_ulogic;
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
      r.check <= false;
      r.valid <= '0';
      r.error <= '0';
      r.frame <= frame_zero_c;
    end if;
  end process;

  transition : process(r, byte_i, first_i, valid_i) is
    variable left : natural range 0 to frame_size_c;
    variable crc : crc_state_t;
  begin
    rin <= r;

    rin.check <= false;
    rin.valid <= '0';
    rin.error <= '0';

    if r.check then
      if crc_is_valid(crc_params_c, r.crc) and payload_is_valid(r.shreg) then
        rin.frame <= unpack(r.shreg);
        rin.valid <= '1';
      else
        rin.error <= '1';
      end if;
    end if;

    if valid_i = '1' then
      left := r.left;
      crc := r.crc;
      if first_i = '1' then
        left := frame_size_c;
        crc := crc_init(crc_params_c);
      end if;

      if left /= 0 then
        rin.crc <= crc_update(crc_params_c, crc, byte_i);
        if left > crc_size_c then
          rin.shreg <= shift_left(r.shreg, byte_i);
        end if;
        rin.left <= left - 1;
        if left = 1 then
          rin.check <= true;
        end if;
      end if;
    end if;
  end process;

  frame_o <= r.frame;
  valid_o <= r.valid;
  error_o <= r.error;

end architecture;
