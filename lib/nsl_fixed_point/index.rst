=====================
 Fixed point library
=====================

Fixed point library models numbers where the format is an
elaboration-time configuration record taken by every operation,
allowing mixed signedness and formats on operands.

* `Fixed point <fixed_point/>`_ formats, values and operations,

* `Serialization <serialization/>`_ of values and vectors to byte
  strings, with configurable container size, alignment, padding and
  byte order,

* `Stream <stream/>`_ accessors carrying vectors of samples over
  AXI4-Stream beats.
