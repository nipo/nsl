=====================================
 NTDP sender and receiver on one board
=====================================

Runs an NTDP sender and an NTDP receiver on the Sipeed Tang 25K, with
independent time bases:

* the sender runs off the board 50 MHz crystal (PLL to 100 MHz) and
  distributes a free-running time starting at second 0,
* the receiver runs off the FPGA internal oscillator (105 MHz
  nominal, loose tolerance) and steers its own time base from the
  received ticks (``ntdp_demo_receiver``: phase step plus frequency
  loop on each tick).

The NTDP line runs at 5 Mbit/s, one frame and one tick every 51.2 us.

Wiring
======

Put a jumper between J3 pins 9 (sender output) and 10 (receiver
input).

Optional: an 8-LED PMOD on J4, two 7-segment PMODs (Sipeed DTX2) on
J5 (sender second, low byte) and J6 (receiver second, low byte).

Signals
=======

==== ========================================================
J3    Signal
==== ========================================================
1-2   Ground reference (driven low)
3     Receiver tick strobe, 100 ns pulse
4     Driven high
5     Sender tick strobe, 100 ns pulse
6     Receiver locked
7     Sender PPS, 10 ms pulse
8     Receiver PPS, 10 ms pulse
9     NTDP sender output
10    NTDP receiver input
==== ========================================================

==== ========================================================
LED   Meaning
==== ========================================================
1     Sender PPS
2     Receiver PPS
3     Receiver synced (ticks are timed)
4     Receiver locked (last phase error below 100 ns)
5     Frame error (50 ms per error)
==== ========================================================

S1 resets the receiver, S2 resets the sender.

On a scope, J3 pins 7 and 8 rising edges should coincide within a few
receiver clock cycles once LED 4 is lit. J3 pins 5 and 3 show the
sender tick edge and the receiver tick strobe; their distance is the
receiver tick latency (7 UI + about 16.5 cycles of 105 MHz, about 860 ns),
which the receiver compensates.

Simulation
==========

``sim/`` runs the sender and two receivers with oscillators 3% slow
and 4% fast, and checks that receiver time tracks sender time within
30 ns after convergence, PPS included::

    cd sim
    gbs project build

Build
=====

::

    gbs project build

Result is ``ntdp.fs``.
