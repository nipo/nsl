=====================
 Fixed point library
=====================

Fixed point library models numbers where the format is an
elaboration-time configuration record taken by every operation,
allowing mixed signedness and formats on operands.

* `Fixed point <fixed_point/>`_ formats, values and operations,

* `Complex <complex/>`_ values sharing one format for both parts,
  with complex products built from four or three multipliers,

* `Serialization <serialization/>`_ of values and vectors to byte
  strings, with configurable container size, alignment, padding and
  byte order,

* `Stream <stream/>`_ accessors carrying vectors of samples over
  AXI4-Stream beats,

* `ROM <rom/>`_ of values given as reals, single and dual port,

* `RAM <ram/>`_ storing values in their bit width,

* `FIFO <fifo/>`_ of sample streams, storing samples in their bit
  width, single or dual clock.
