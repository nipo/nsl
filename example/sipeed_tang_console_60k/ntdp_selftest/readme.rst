=========================
 NTDP self-test, one FPGA
=========================

Goal
====

An NTDP sender and an NTDP receiver in one FPGA, each in its own
clock domain on its own oscillator, observed by a controller in a
third domain that assumes nothing about the other two.  The receiver
disciplines its time base from NTDP ticks; the controller measures
how well, injects faults and resets either side.

Peripherals:

* icesugar PMOD-LCD-096 (ST7735, 160x80) in J7: status screen,
* J6: scope points,
* A21 (SDRAM header): sender PPS,
* either board button: cuts the NTDP line while held,
* done LED: receiver locked; ready LED: SI5351 initialized and
  receiver PLL locked,
* USB2 connector, at full speed: gatecap rack
  (``../pinout/usb_fs.cst``).

Architecture
============

::

  SoM 50 MHz crystal (V22) -> PLL -> 80 MHz   sender
                                  -> 60 MHz   USB (gatecap)
  carrier 25 MHz crystal -> SI5351 CLK2 (V10), 25 MHz
                           -> PLL -> 80 MHz   receiver
  FPGA internal oscillator, ~52.5 MHz         controller

  sender domain:
    clock_adjustable (free running) -> ntdp_tx (5 Mbit/s)
                                    -> pps_ticker
  NTDP line -> line fault injection (controller) -> receiver
  receiver domain:
    ntdp_rx -> discipline_tick_source -> discipline_pi_servo
      -> discipline_clock_driver -> clock_adjustable -> pps_ticker
    discipline_tick_source -> discipline_step_applier -^
  controller domain:
    SI5351 setup over I2C, PPS probes, event counters, resets,
    LCD, gatecap panel and I2C analyzer

NTDP itself only says when each tick happened (``ntdp_rx`` pairs a
validated frame with the tick that follows it); steering the receiver
is the generic ``nsl_time`` discipline chain: per-tick offsets
averaged over 2**14 ticks (one servo measurement every 0.84 s), the
PI servo (kp 1, ki 4, see ``tests/precise_clock/tick_source``)
steering the time base increment, steps beyond 100 us.

The receiver clock comes from the SI5351, which the controller
programs at startup: PLLA at 800 MHz from the crystal, CLK2 at 25 MHz
from multisynth 2, the other outputs off.  Until then, CLK2 may be
absent; the receiver PLL stays unlocked and holds the receiver in
reset.

The controller domain runs on the internal oscillator, which never
stops: resetting either side, or reprogramming the SI5351, leaves the
controller, the screen and the gatecap panel running.

PPS measurement
---------------

Each side's PPS is stretched in its own domain and timestamped by the
*other* side's time base:

* ``probe_rx``: receiver time at the sender PPS edge,
* ``probe_tx``: sender time at the receiver PPS edge,

both as nanoseconds from the probing time base's nearest second.
``(probe_rx - probe_tx) / 2`` is the receiver lead over the sender;
``(probe_rx + probe_tx) / 2`` the probing latency (stretchers,
synchronizers, edge detection), which cancels out of the lead.  The
controller also stamps both edges with its own cycle counter
(``coarse_skew``), a view that relies on neither time base.

Status screen
=============

::

  # SYN* LCK*  NTDP SELFTEST    heart on the receiver second, sync
                                and lock as filled or hollow dots
  TX 0000002A  RX 0000002A      both seconds (yellow if they differ)
  SKEW +00000007 ns             receiver PPS lead, from the probes
  LAT  +0000002F C+0000         probe latency, coarse skew (cycles)
  OFFS +0000000A ns             last per-tick offset
  FREQ +000DA3 ppb              servo correction
  TICK 1A2B  GAP  0004          timed ticks, sequence gaps
  ERR  0002  STEP 0003          frame errors, steps
  LOSS 0005  RST  0001/0001     sync losses, sender/receiver resets
  PLL TX* RX*  I2C*             PLL locks, SI5351 initialized

Values are hexadecimal, signed ones as sign and magnitude.  Skew and
offset are green within 100 ns, yellow within a microsecond, red
beyond.  ``FREQ`` is the relative rate of the two crystals as the
servo sees it: the receiver oscillator against the sender time base.

Scope points
============

==== ==============================================
J6    Signal
==== ==============================================
1     Sender PPS, 10 ms pulse
2     Receiver PPS, 10 ms pulse
3     NTDP line, as the receiver sees it
4     Receiver locked
==== ==============================================

Debug frontend
==============

A gatecap rack (``description.yaml``) is a Full Speed USB device on
the board's USB2 connector.  A host enumerates it under a name
derived from the rack's contents::

  acrobe info enumerate

and reaches it as ``gatecap-XXXXXXXX/gatecap``:

* ``rates``: every clock against the SoM crystal: sender, USB, raw
  SI5351 CLK2, receiver, controller (the internal oscillator's actual
  rate).
* ``panel``: the controller status above, line controls
  (``line_cut``, ``line_invert``), and ticks: ``reset_tx``,
  ``reset_rx``, ``line_glitch``, ``si5351_init``.
* ``i2c``: run-length encoded logic analyzer on the SI5351 bus, in the
  controller domain; a whole initialization fits.

``status.py`` dumps rates and panel, after optional actions::

  acrobe run status.py gatecap-XXXXXXXX/gatecap
  acrobe run status.py gatecap-XXXXXXXX/gatecap reset-rx
  acrobe run status.py gatecap-XXXXXXXX/gatecap cut
  acrobe run status.py gatecap-XXXXXXXX/gatecap uncut glitch

Bring-up ladder
===============

1. ``rates``: ``tx`` 80 MHz, ``usb`` 60 MHz, ``ctl`` around
   52.5 MHz.  ``rx_ref`` before and after ``si5351_init`` tells what
   the SI5351 was doing on its own and whether the FPGA reaches it.
2. SI5351: ``si5351_done`` set, ``rx_ref`` at 25 MHz, ``rx`` at
   80 MHz, ``PLL RX*`` on screen.  If not, capture ``i2c`` while
   firing ``si5351_init``: no answer at 0x60 means the debug bridge,
   which shares the bus (``../pinout/pll.cst``), holds it.
3. NTDP: ``SYN*``, then one ``STEP``, then ``LCK*`` within a few
   frames; ``TICK`` counting at 19.5 kHz.
4. Servo: ``FREQ`` settling at the crystals' relative error within
   a minute, ``OFFS`` and ``SKEW`` within tens of nanoseconds.
5. Faults: ``line_glitch`` adds to ``ERR`` or ``GAP`` without a step,
   ``line_cut`` or a button counts a ``LOSS`` and relocks without a
   step,
   ``line_invert`` changes nothing, ``reset_rx`` and ``reset_tx``
   each cost one step.
6. Scope: J6 pins 1 and 2 against each other; their distance should
   match ``SKEW``.

Simulation
==========

* ``sim/``: the self-test core with three unrelated clocks, over a
  few milliseconds: lock, two second boundaries, glitches, a line
  cut, an inverted line, both resets, and every counter.  The servo
  measures once a second, too slow to converge in simulation; that is
  covered by ``tests/precise_clock/tick_source``.
* ``sim_boundary/``: the board top itself, with the simulation models
  of the PLLs and the internal oscillator: generates the gatecap
  observer, checks the receiver locks and the SI5351 setup goes out
  on I2C (nothing answers).

Run either with ``gbs project build`` in its directory.

Open points
===========

* The SI5351 bus is shared with the debug bridge, which may also
  drive it.

Build::

  gbs project build
