library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_bnoc, nsl_amba;
use nsl_data.bytestream.all;
use nsl_amba.axi4_stream.all;

package flit is

  type mii_flit_t is record
    data   : std_ulogic_vector(7 downto 0);
    valid  : std_ulogic;
    error  : std_ulogic;
  end record;

  constant axi4_flit_cfg : config_t := config(1, user => 1, last => true);

  component mii_flit_from_committed is
    generic(
      ipg_c : natural := 96; -- bits
      pre_count_c : natural := 8; -- flits, not including SFD
      handle_underrun_c: boolean := true
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      committed_i : in nsl_bnoc.committed.committed_req;
      committed_o : out nsl_bnoc.committed.committed_ack;

      underrun_o : out std_ulogic;

      -- Whether we are currently in a packet
      -- When implementing a Phy, this can be mapped to CRS.
      packet_o : out std_ulogic;
      flit_o : out mii_flit_t;
      ready_i : in std_ulogic;
      -- Set in the cycle the SFD flit is taken (ready_i set),
      -- combinationally from ready_i.
      sfd_o : out std_ulogic
      );
  end component;

  -- Every frame starting with a valid preamble and SFD yields
  -- exactly one packet, a frame without any data byte yields a one
  -- byte packet flagged in error.
  --
  -- sfd_o is set in the cycle the SFD flit of such a frame is taken
  -- (valid_i set), combinationally from the flit input: one pulse per
  -- packet, in packet order.
  component mii_flit_to_committed is
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      flit_i : in mii_flit_t;
      valid_i : in std_ulogic;

      committed_o : out nsl_bnoc.committed.committed_req;
      committed_i : in nsl_bnoc.committed.committed_ack;
      sfd_o : out std_ulogic
      );
  end component;

  component mii_flit_from_axi4_stream is
    generic (
        ipg_c             : natural := 96; -- bits
        pre_count_c       : natural := 8; -- flits, not including SFD
        handle_underrun_c : boolean := true
    );
    port (
        clock_i   : in std_ulogic;
        reset_n_i : in std_ulogic;

        in_i : in  master_t;
        in_o : out slave_t;

        underrun_o : out std_ulogic;
        packet_o   : out std_ulogic;
        flit_o     : out mii_flit_t;
        ready_i    : in  std_ulogic;
        -- As for mii_flit_from_committed
        sfd_o      : out std_ulogic
    );
  end component;

  -- Every frame starting with a valid preamble and SFD yields
  -- exactly one packet, a frame without any data byte yields a one
  -- byte packet flagged in error.
  component mii_flit_to_axi4_stream is
    port (
        clock_i   : in std_ulogic;
        reset_n_i : in std_ulogic;

        flit_i  : in mii_flit_t;
        valid_i : in std_ulogic;

        out_o : out master_t;
        out_i : in  slave_t;
        -- As for mii_flit_to_committed
        sfd_o : out std_ulogic
    );
  end component;

end package flit;
