Region decoupling
=================

When a region of the design is dynamically reconfigured, its outputs
take arbitrary values and its state is lost. Decouplers keep it from
disturbing its neighbours in the meantime.

* :vhdl:component:`nsl_isolation.decoupler.decoupler_sequencer` handles the
  region as a whole. On a decoupling request, it may first ask the
  region to finish its work (shutdown and acknowledge), then has the
  stream decouplers close at their packet boundaries, then puts the
  region in reset. If this takes too long, it has the decouplers cut
  at once. Once request is withdrawn, it first releases the reset,
  then opens the gates.

* :vhdl:component:`nsl_isolation.decoupler.axi4_stream_decoupler` gates one
  AXI4-Stream, in either direction across the boundary. It closes
  between packets, so that no packet is cut. A cut it is forced to
  do ends the packet cleanly: a closing beat to the downstream side,
  the rest of the packet dropped upstream.

* :vhdl:component:`nsl_isolation.decoupler.signal_decoupler` gates plain
  signals leaving the region: while decoupled, they take their rest
  value.

A region with one input and one output stream uses one sequencer and
two gates::

                 decouple, force           decouple, force
                       |                         |
                       v                         v
                   +------+     +--------+   +------+
  in ------------->| gate |---->| region |-->| gate |-----> out
                   +------+     +--------+   +------+
                       |          ^    |         |
                closed |   reset, |    | ack     | closed
                       |  shutdown|    |         |
                       v          |    v         v
  decouple ------------------> sequencer <--------+
                                   |
                                   +-----> decoupled

The decoupling request is a plain signal. It may come from a register
on any bus.

What is lost on decoupling:

* Without acknowledge from the region, the work the region holds: a
  packet it took and did not answer yet. Packets on the boundary are
  never cut.
* With acknowledge, nothing, as long as the region keeps its side:
  once asked to shut down, start no new packet, complete the started
  ones, then acknowledge.
* On timeout, the packets in flight are cut and ended cleanly; the
  gate reports it (truncated_o).

There is no decoupler for AXI4-MM: cutting a transaction between its
address and its response would block the interconnect.
