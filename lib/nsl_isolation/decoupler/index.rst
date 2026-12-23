Region decoupling
=================

When a region of the design is dynamically reconfigured, its outputs
take arbitrary values and its state is lost. Decouplers keep it from
disturbing its neighbours in the meantime.

* :vhdl:component:`nsl_isolation.decoupler.decoupler_sequencer` handles the
  region as a whole. From a decoupling request, it gates interfaces
  and puts the region in reset. Once request is withdrawn, it first
  releases the reset, then opens the gates.

* :vhdl:component:`nsl_isolation.decoupler.axi4_stream_decoupler` gates one
  AXI4-Stream interface, in either direction. While decoupled,
  neither side sees any handshake from the other.

* :vhdl:component:`nsl_isolation.decoupler.signal_decoupler` gates plain
  signals leaving the region: while decoupled, they take their rest
  value.

A region with one input and one output stream uses one sequencer and
two gates::

                  +-----------+  decoupled
  decouple ------>| sequencer |-----+------------------+
                  +-----------+     |                  |
                        | reset     |                  |
                        +-----------|--------+         |
                                    v        v         v
                                +------+ +--------+ +------+
  in -------------------------->| gate |>| region |>| gate |---> out
                                +------+ +--------+ +------+

The decoupling request is a plain signal. It may come from a register
on any bus.

Cut is immediate, it does not wait for the end of a beat or packet.
Beats stored in the region are lost, packets may be truncated. When
this matters, stop traffic before decoupling.

There is no decoupler for AXI4-MM: cutting a transaction between its
address and its response would block the interconnect.
