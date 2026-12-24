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

* :vhdl:component:`nsl_isolation.decoupler.axi4_mm_decoupler` gates one
  AXI4-MM (or AXI4-Lite) port, in either direction: a slave in the
  region, or a master in it. It closes between transactions: no new
  one, and those started complete (write up to its response, read up to
  its last data). While closed, requests wait (``MM_HOLD``), or are
  answered at once with SLVERR, read data zero (``MM_ERROR``).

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
this library does so (see `Linux driver`_).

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

Toward the region (``to_region_c``), a first beat shown and not taken
yet when the gate closes is withdrawn: the region may refuse new
packets once asked to shut down, and is reset next. If the request is
then cancelled, the region saw a beat withdrawn without handshake,
which AXI does not allow: region modules should only act on
handshakes. Toward the static side, a beat shown is kept until taken.

AXI4-MM ports
-------------

An AXI4-MM gate takes its decoupling request from the input step for a
slave in the region (requests go in), from the output step for a master
in the region.

Draining keeps the transactions whole: write data sent ahead of its
address gets its address through, and the other way round; a request
shown when draining starts is kept until taken (on either side: a slave
in the region must go on serving requests after it acknowledged a
shutdown).

While closed:

* ``MM_ERROR``, for a slave in the region: a master outside, a CPU
  typically, gets SLVERR at once, never waits on the region (a waiting
  CPU, or an interconnect that keeps one access at a time per master,
  could block the very driver that is reconfiguring). A CPU access
  then traps: software must not access the region while it is
  decoupled.
* ``MM_HOLD``, for a master in the region: its requests wait. It is
  reset next anyway.

A master in the region whose transactions do not complete (a slave
outside that stalls) keeps it coupled: as for streams, the request is
then withdrawn after a while.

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

Linux driver
------------

``linux/nsl-dfx-decoupler.c`` drives the control registers of a region
(as the NSL gbs plugin generates them) as an FPGA bridge, compatible
``"nsl,dfx-decoupler"``. It is based on the Xilinx PR decoupler driver,
with a handshake: before an FPGA region loads a partial bitstream, it
asks for decoupling and waits for the region to report decoupled. If
that does not happen within ``nsl,timeout-ms`` (1000 ms by default), it
withdraws the request and the load fails with ``-ETIMEDOUT``: the module
loaded before keeps running, untouched. See ``linux/README.rst``.
