=================
 JESD204 library
=================

This library connects data converters to streams of fixed point
samples over JESD204B and JESD204C links. It goes on top of the lanes
of ``nsl_transceiver``.

A link is described once, by a configuration record. Lane
configurations, stream configurations and adapters all take it.

* ``jesd204`` has the configuration record, and what derives from it,

* ``adapter`` has the receiver and the transmitter, between vectors of
  lanes and vectors of sample streams,

* ``link`` has the link layer of one lane, for each encoding,

* ``coding`` has scramblers, parity codes, sync words and the initial
  lane alignment sequence.

Describing a link
=================

:vhdl:func:`nsl_jesd204.jesd204.config` takes parameters of the data
sheet of a converter, and defaults others to the smallest legal value.
It fails at elaboration if the description does not hold.

This is a converter with 4 channels of 12 bits at 1280 MSPS, on 8
lanes. Each channel uses two lanes, one for even samples, one for odd
samples. For the standard, this is a device with 8 converters.

.. code:: vhdl

  constant link_c : config_t := config(
    encoding => JESD204_64B66B,
    check => JESD204_CHECK_CRC12,
    lane_count => 8,
    channel_count => 4,
    interleave => 2,
    frame_sample_count => 2,
    sample_width => 12,
    sample_rate_khz => 1280000,
    stream_count => 4);

Lane rate (7.92 Gbps), frame length (3 octets) and extended multiblock
length (3 multiblocks) derive from that. ``lane_map`` and
``lane_invert`` tell how the board connects lanes.

Streams have a limited width. ``stream_count`` spreads channels over
more than one. They all have the same configuration and present beats
in the same cycles.

Receiving
=========

.. code:: vhdl

  constant cluster_c : nsl_transceiver.cluster.config_t
    := nsl_transceiver.cluster.config(
      lanes => lane_configs(link_c),
      ...);
  constant stream_c : nsl_fixed_point.stream.q_stream_config_t
    := rx_stream_config(link_c);

  receiver: nsl_jesd204.adapter.adapter_receiver
    generic map(
      config_c => link_c
      )
    port map(
      reset_n_i => reset_n_s,
      clock_i => sample_clock_s,

      lane_clock_i => lane_rx_clock_s,
      lane_i => rx_m_s,
      lane_o => rx_s_s,

      sync_n_o => sync_n_s,
      stream_o => samples_s,
      status_o => status_s
      );

Metadata goes with samples:

* :vhdl:func:`nsl_jesd204.jesd204.is_error` tells whether a sample was
  received in error,

* :vhdl:func:`nsl_jesd204.jesd204.is_restart` tells whether samples
  are missing before a beat,

* control bits of the converter are in the lane sideband of the
  stream.

What an error covers depends on the link:

============ =================================================
Link         Samples flagged
============ =================================================
8b/10b       Those with an octet from a wrong code group, and
             the two octets after when scrambled
CRC-3, 12    All of the multiblock, and the block after
FEC          Same, for multiblocks that cannot be corrected
No check     Those of blocks with a wrong sync header
============ =================================================

Flagging a multiblock takes having received the next one. Receivers
delay samples by 64 blocks with a CRC, and 101 blocks with FEC.

Transceivers without a block coder
==================================

``lane_configs(link_c, raw_64b66b => true)`` leaves lanes of a 64b/66b
link in raw mode. Put a
:vhdl:component:`nsl_transceiver.block_66b.block_66b_lane` between
each of them and the adapter.

Limits
======

* Subclass 0 only: there is no SYSREF, latency changes every time the
  link starts.

* No separate control words (CF is 0), no 64b/80b encoding.

* The command channel of 64b/66b links is ignored on reception, and
  idle on transmission.

* One device per receiver.
