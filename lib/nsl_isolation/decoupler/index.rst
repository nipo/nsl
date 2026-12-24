Region decoupling
=================

When a region of the design is dynamically reconfigured, its outputs
take arbitrary values and its state is lost. Decouplers keep it from
disturbing its neighbours in the meantime.

* :vhdl:component:`nsl_isolation.decoupler.decoupler_sequencer` handles the
  region as a whole. On a decoupling request, it may first ask the
  region to finish its work (shutdown and acknowledge), then closes
  the decouplers of interfaces going into the region, then those of
  interfaces coming out of it, then puts the region in reset. Once the
  request is withdrawn, it first releases the reset, then opens the
  decouplers. A request withdrawn before the region is decoupled
  cancels: decouplers open again, the region was never reset.

* :vhdl:component:`nsl_isolation.decoupler.axi4_stream_decoupler` gates one
  AXI4-Stream, in either direction across the boundary. It closes
  between packets, so that no packet is ever cut. While closed, it
  holds its upstream (``STREAM_HOLD``) or drops its packets, whole
  (``STREAM_DROP``).

* :vhdl:component:`nsl_isolation.decoupler.signal_decoupler` gates plain
  signals leaving the region: while decoupled, they take their rest
  value.

A region with one input and one output stream uses one sequencer and
two gates::

                  decouple_in               decouple_out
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

Order of closing
----------------

Inputs close first, outputs once every input is closed. A pipelined
region, whose output starts before its input packet ends, could not
finish its input packet behind a closed output: with both closing at
once, an output gate idle at the time of the request closes, the
pipeline fills, the input packet never ends, and the input gate never
closes.

No timeout
----------

Decoupling waits for boundaries, and for the region's acknowledge,
as long as it takes. A region that never acknowledges, or a sender
that never ends its packet, keeps the region coupled. Whoever asks
decides how long to wait on ``decoupled_o``, then withdraws the request
to give up: nothing was cut, the region goes on. The Linux driver of
this library does so (see below).

Policies
--------

What a closed stream gate does with its upstream depends on what
surrounds the region, so it has no default:

* ``STREAM_HOLD``: upstream waits. Right for a sender that can wait,
  when nothing may be lost at the gate.
* ``STREAM_DROP``: upstream packets are taken and discarded, whole. Right
  for a sender that cannot wait (a live source, one shared with other
  receivers), when the receiver tolerates missing packets.

On an output (from the region), ``STREAM_DROP`` lets the region send what
it still has into nothing instead of being held.

What is lost on decoupling
--------------------------

* Without acknowledge from the region, the work the region holds when
  its outputs close: a packet it took and did not answer yet. Packets
  on the boundary are never cut.
* With acknowledge, nothing, as long as the region keeps its side:
  once asked to shut down, start no new packet, complete the started
  ones, then acknowledge. Shutdown may be withdrawn (cancel): the
  region then goes on.
* With ``STREAM_DROP``, the packets dropped while closed.
