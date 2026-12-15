===========================
 Agilex 5 HSIO LVDS SERDES
===========================

``nsl_altera.lvds_serdes`` drives the LVDS SERDES of Agilex 5 HSIO
banks with plain VHDL, without the ``intel_lvds`` IP. It instantiates
the hard atoms the IP would, with the same settings.

Sources other than the package are only registered for Agilex 5 parts
(``target_part`` matching ``A5E*``). There is no simulation model.

Structure
=========

An HSIO byte holds 12 pins, i.e. 6 differential pairs. Pair *p* sits on
pins 2\ *p* and 2\ *p*\ +1 of the byte. Every pair of a byte is either
unused, a transmitter or a receiver, as given to
:vhdl:component:`lvds_serdes_byte <nsl_altera.lvds_serdes.lvds_serdes_byte>`.
The pair index of each pin is fixed by the silicon: placement fails
when the declared usage does not match the pins the byte is placed on.

Transmitters only serialize by 4. Every byte exchanges 4-bit words with
the core, element 0 first on the line, on a core clock at a quarter of
the bit rate.

Receivers run in DPA-FIFO mode: each one picks the best of 8 VCO phases
on its own, then crosses to the core clock through a FIFO. This needs
the far end to send at the exact bit rate of the local PLL, from a
common reference (mesochronous link). Word alignment is the user's.

:vhdl:component:`lvds_serdes_pll <nsl_altera.lvds_serdes.lvds_serdes_pll>`
is the IOPLL in LVDS mode, with the core clock generator. Its VCO runs
at the bit rate, which must be an integer multiple of the reference. It
may also produce a fabric clock, at the bit rate divided by
``fabric_divisor_c``, for 8b/10b words for instance. The PLL must sit
in the bank of the bytes it drives, and the reference must come in on a
pin it can use.

Timing constraints
==================

``lvds_serdes.sdc`` is registered as a ``quartus-sdc`` source of the
partition. It creates the clocks of the PLL and of the byte fabric
adaptors, and the exceptions of the periphery transfers, for every
instance. The user declares the reference clock on its input port, and
gets these clocks, named after the PLL instance:

* ``<pll>|core``: core clock;
* ``<pll>|fabric``: fabric clock, if enabled;
* ``<pll>|vco``, ``<pll>|phy``, ``<pll>|sync``: periphery clocks.

The DPA lock and bit slip status outputs are asynchronous, their paths
are not timed.
