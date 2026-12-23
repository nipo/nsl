# nsl_transceiver — intent and state

State snapshot: as of "nsl_transceiver/cluster: Instantiate proper null APB bus for bulk IO backend".

## Purpose

FPGA vendors ship hard transceiver macroblocks that bundle, in one
primitive:

* zero to N PLLs,
* N serializers and N deserializers (today, typically 4 of each),
* a varying amount of offloaded protocol support (8b/10b, 64b/66b,
  scramblers, gearboxes),
* a varying amount of serial stream handling (CDR, comma alignment,
  elastic buffering, channel bonding).

Every vendor exposes this with a different port map, a different
naming scheme and a different split between what the macroblock does
and what the fabric must do. `nsl_transceiver` provides one portable
contract on top of them, so that link- and transport-layer
infrastructure can be written once and built for several targets.
Target families in scope: Gowin GW5A, Altera Agilex 5, Xilinx
7-series, Xilinx Ultrascale+.

## Scope and non-goals

**In scope**: a portable component whose shape maps onto one vendor
macroblock, a portable per-lane signal contract, and protocol
adapters written against that contract.

**Not in scope**: supporting every configuration every vendor
permits. The goal is sharing most of an implementation across
targets, not universal coverage. A protocol that a given target
cannot do natively is simply not available on that target.

**Not on the critical path**: dynamic reconfiguration. It is needed
to bring a link up but is not on the datapath, so it is not
optimized. It is uniformly a set of read/write registers behind a
vendor-specific bus; the abstraction is a wrapper onto a standard bus
(APB), and higher-level sequencing is expected to live in software or
in a per-adapter init ROM.

## Design decisions and their rationale

### Cluster, not "quad", not "group"

The portable unit is a *cluster* (`nsl_transceiver.cluster`), matching
one vendor macroblock. "Quad" is the count that happens to be common in
current silicon; it has been 2 in the past and is likely to be 6 or 8
in the future, so it does not belong in a type name.

"Group" would have read at least as naturally, but VHDL has reserved
the word since the 1993 standard, for group and group template
declarations. A `package group` does not parse.

### Structure mirrors what the vendor wizards produce

Gowin's IP generator handles a multi-protocol split quad by emitting:
one protocol-dependent IP per lane group, one clock/PLL configuration
for the whole quad, and RTL glue between the two. The result is one
macroblock per quad whose port map is the union of all user-side
connections. `nsl_transceiver` uses the same decomposition:

* one entity that maps to one macroblock (`transceiver_cluster`),
* a cluster-wide config (`cluster.config_t`) holding PLLs, reference
  clock routing and lane count,
* an array of per-lane configs (`lane.config_t`),
* an array of per-lane IO records carrying only what the cluster entity
  and the protocol adapters need to agree on.

This matters because one quad routinely serves several protocols at
once — 10G Ethernet on one lane and USB3 on another, or four lanes
carrying 2×10G to two different peers — each with its own reference
clock and PLL assignment.

### Worst-case dimensioning with don't-cares

`lane` records carry the maximum width of every field; a lane's
`config_t` declares which subset is meaningful, and unused bits are
driven to `'-'`. This is the construct already used by
`nsl_amba.axi4_stream` and `nsl_amba.axi4_mm`, and synthesis prunes
it well.

The chosen worst case targets 40 Gb/s per lane against a 150 MHz
fabric clock — a serial/parallel ratio near 256 — with room for two
ancillary bits per data byte:

* `max_data_byte_count_c = 32` (32×8 data bits),
* one `aux_t` byte per data byte,
* handshake, lane status and opaque control/status carriers.

### Split TX and RX, shared PMA reset

TX and RX are two independent unidirectional bundles rather than a
single master/slave pair, because a lane's TX and RX are not
necessarily owned by the same adapter. A daisy-chain ring — four
devices where each TX feeds the next device's RX — needs them wired
separately. PMA reset stays shared, because one primitive serves both
directions; an application splitting TX and RX ownership combines the
two reset requests itself.

### The lane config states the required interface, not the implementation

`lane.config_t` describes what the adapter needs at the transceiver
boundary: parallel width, encoding, alignment patterns, line rate,
PLL and refclk routing, analog tuning. Whether the vendor primitive
provides a feature natively or the cluster architecture supplies it in
fabric logic is an implementation detail of the backend, not
something the user configures.

This is deliberate: vendor communication IPs are themselves a mix of
macroblock functionality and fabric glue. There is no performance
argument for the vendor's version over a portable one — hand-placed
timing-critical IP is not what modern vendor IP actually is.

### Records rather than AXI4-Stream at the lane boundary

Using AXI4-Stream for the transceiver/protocol boundary was
considered — `tuser` can carry K and error bits predictably, and it
would bring width adapters, FIFOs and CDCs for free. Dedicated
records were chosen instead, because the lane boundary carries a
large amount of non-stream sideband (PMA/PCS resets, lock and
alignment status, alignment triggers, channel-bonding control) that
does not fit a stream interface. An AXI4-Stream profile remains a
reasonable *adapter* to write on top of the lane records.

### Portability by build-system file selection

There is one `nsl_transceiver.cluster` package with a portable
`transceiver_cluster` component declaration, and one vendor entity +
architecture per target in its own `transceiver_cluster_<vendor>.vhd`.
The subset Makefile gates each vendor file on `hwdep` and
`target_part`, so exactly one lands in the working library. There is
no `cluster_gw5a` package to name in user code.

When a backend eventually needs to express primitive constraints
(supported rates per PLL, VCO ranges, lane-to-PLL routing rules), the
pattern to follow is the one used by
`lib/nsl_clocking/pll/pll_config_series67.pkg.vhd` (declaration) and
`pll_config_series7.vhd` (backend body), with raw constants under
`lib/nsl_hwconfig/`. See `cluster/index.rst` for the full description.
That layering is not in place yet, on purpose — there is no
vendor-specific content in the package today.

### Reference clock binding by opaque identifier

Reference clock topology is hardware-dependent, so the cluster takes an
array of refclk inputs plus a generic array of identifiers saying
what each entry is:

```vhdl
inst: nsl_transceiver.cluster.transceiver_cluster
  generic map(
    ref_clock_c => (0 => clock_id("ref0"), 1 => clock_id("fabric"))
    )
  port map(
    ref_clock_i(0) => ref_clock_0_i,
    ref_clock_i(1) => fabric_clock_i
    );
```

`nsl_transceiver.target.clock_id(name)` is declared target-agnostically
and has one target-specific package body, selected the same way the
cluster backend is. Names are portable strings; the returned integers
are implementation-defined. This avoids adding one entity port per
possible clock source, and avoids ambiguity about which port a
configuration actually uses.

### Reset polarity

`reset_n_i` everywhere. Mixed reset polarity within one block is not
acceptable.

## Package layout and current state

| Package | State |
|---|---|
| `lane` | Complete signal contract and config types. No entities. |
| `target` | `clock_id()` declaration + GW5A body. |
| `cluster` | Portable component + config types + `is_valid()`. GW5A backend implemented. |
| `dynamic_reconfig` | **Declaration only** — `apb_arbiter` component is declared with no entity behind it. |
| `cuff` | `cuff_adapter` entity, covered by `tests/transceiver/cuff_adapter`. |
| `sgmii` | `sgmii_adapter` entity |

Note that the package is `cuff` and the entity inside it is
`cuff_adapter`: packages and entities share one namespace per VHDL
library, so a subset package cannot carry the same name as an entity
it declares.

### `lane`

`config_t` covers enable, `data_byte_count`, encoding
(`RAW`/`8B10B`/`64B66B`/`128B130B`), line rate, PLL index, refclk
index, user clock group index, per-direction polarity invert,
loopback mode, `sync_t` and `analog_t`.

`sync_t` carries comma value/mask/length, a `comma_negated` flag,
clock-correction pattern and idle pattern, each pattern with K flags
telling which of its bytes are control symbols. The flags exist
because protocols differ there: 1000BASE-X rate-matches on
/K28.5/D16.2/, one control symbol then a data one, USB on its SKP
ordered set, K28.1 K28.1. `comma_negated` exists
because transceivers without runtime RX polarity invert need to be
given a negated comma pattern at elaboration when the upstream device
sends with reversed differential polarity.

`tx_master_t` carries `control` and `control_h` — two opaque sideband
vectors, because some primitives expose two independent runtime
control inputs per lane — plus `c2i_clock`, an adapter-driven per-lane
fabric clock needed by encodings where the protocol IP owns the
lane's interface clock.

The per-byte `aux_t` layout is normative per encoding, documented in
`lane.pkg.vhd`: for `ENCODING_8B10B`, TX bit 0 is the K flag, bits 1
and 2 force a running disparity and give its value, and RX bits 0 to
3 are K flag, invalid code group, wrong running disparity and the
disparity the group was decoded with. `control` and `status` carry
only what no portable field covers, which is why the K flag lives in
`aux` even on the backends whose primitive takes it on a dedicated
input: GW5A spends its entire lane control word on the primitive and
has no room to put it there.

### `cluster`

`config_t` holds lane count, PLL count, refclk count, user clock
group count, a `pll_config_vector`, a `refclk_config_vector` and a
`lane.config_vector`.

The refclk entries describe the board: each gives the rate of the
clock arriving on one `ref_clock_i` port, named by its position in
the `ref_clock_c` binding. A clock a PLL multiplies therefore has its
rate stated twice, once there and once in `pll_config_t`, and
`is_valid()` rejects a configuration where the two disagree or where
an enabled PLL has no rate. Clocks no PLL multiplies — the
housekeeping clock a backend's reset sequencer counts on, typically —
are described only in the refclk entries, and a backend asks for one
by target clock identifier through `refclk_port()`, never by
position.

`is_valid()` is otherwise target-agnostic (each enabled lane refers
to an enabled, in-range PLL and an in-range user clock group).
Whether a refclk port exists at all is checked in the vendor
architecture, since the port count is carried by the `ref_clock_c`
generic rather than by `config_t`.

The component exposes per-lane differential pads, per-lane TX/RX
fabric clocks, the four lane record vectors, per-lane PMA reset, and
an APB slave port for configuration. `apb_clock_o` is an *output*:
the configuration bus clock comes from inside the cluster, so the
user-side APB master must clock on it. A backend whose primitive has
no configuration path still drives that clock and still answers the
bus with an error response, so a master shared with other slaves does
not stall on it. The bus shape is published as
`cluster.csr_config_c`.

## GW5A backend

`transceiver_cluster_gw5a.vhd` wraps `GTR12_QUADB`. Elaboration asserts
exactly 4 lanes, at most 2 PLLs (CMU0/CMU1), at most 4 refclk entries,
config validity, per-lane encoding in {RAW, 8B10B, 64B66B}, and
`data_byte_count` in {1, 8}.

Wired: per-lane data packing in the primitive's ten-bit-per-byte
layout (IPUG1024, tables 3-4 to 3-9: byte n at `[10n+7:10n]`, with
8b/10b its K flag at `10n+8`, and on RX a disparity error at `10n+9`
and a code error at `80+n`), `rx_data[87:72]` surfaced through
`rx_master.status`, TX valid / `RX_IF_FIFO_RDEN` handshake against
the primitive's FIFO almost-full/almost-empty flags, PMA and PCS
resets, align trigger, channel-bond start, opaque `CTRL_I` /
`CTRL_I_H` / `C2I_CLK`, a global buffer on the lane PCS TX clock, `CLK_VIQ_I`
fabric refclk slots, and CMU lock status onto `tx_slave.pll_lock`.
The RX interface FIFO is read on the PCS TX clock, so both lane clock
outputs present it, as on the Xilinx backends; without clock
correction, the far end must transmit at the local reference
frequency.

The quad takes its CSR settings from the bitstream only: its AHB
inputs are tied off as the vendor wrappers of init-only protocols tie
them (`CK_AHB_I` and `TEST_DEC_EN` low, `AHB_RSTN` high), and the
configuration bus answers every access with an error, clocked by the
buffered `FABRIC_CM_LIFE_CLK_O`. Driving the AHB inputs from a
`GTR12_UPARA` instead, as protocols with runtime CSR access do, keeps
the quad PLLs from locking with an init-only configuration (seen with
1000BASE-X on lane 0, reference clock on pad 0).

`apb_upar_bridge_gw5a.vhd`, unused by the backend for now, instantiates
`GTR12_UPARA` and maps `nsl_amba.apb.apb_slave` onto the 24-bit-address
/ 32-bit-data UPAR bus. It also surfaces `AHB_RSTN_O` and
`QUAD_CFG_TEST_DEC_EN`, which would feed back into the companion
`GTR12_QUADB`.

### How the primitive was decoded

Gowin's documentation for `GTR12_QUADB` is thin and its port naming is
inconsistent (`LN[0-3]` and `LANE[0-3]` both appear; some two-element
arrays are spelled as an unsuffixed port plus a `1`-suffixed port,
e.g. `FABRIC_REFCLK_INPUT_SEL_I` / `FABRIC_REFCLK1_INPUT_SEL_I`).

Semantics were therefore recovered empirically: 21 IP-generator
configurations were swept across protocol (USB3, 1000BASE-X,
10GBASE-R, JESD204B, custom 8b/10b), refclk source and rate, PLL
choice, lane index, polarity swap, multi-protocol split quads and
4-lane channel bonding; the generated `serdes.v` files were
paired-diffed. `build/support/gw5a_decode/decode.py` produces the
tables in `cluster/gw5a_decoded/`; `audit_vhd.py` cross-checks the
backend's port map against them.

The load-bearing conclusions:

* **Configuration is CSR-driven, not fabric-driven.** Only 40 of 275
  primitive ports vary across the sweep, and they are almost all
  datapath. Per-lane `CTRL_I`, `RATE_I`, `PD_I` and their `_H`
  variants are tied to zero in every configuration; so are the refclk
  input selectors, the CMU reset/power signals, the per-lane CPLL
  trio, and `FABRIC_POR_N_I` despite its name. Rate, encoding,
  polarity invert, equalization and power state all come from CSR
  writes at bitstream load time.
* **The one observed exception**: 1000BASE-X drives
  `FABRIC_LN1_CTRL_I` and `FABRIC_LN1_CTRL_I_H` from named wires when
  placed on lane 1 — probably auto-negotiation or speed control.
  Needs follow-up if a 1000BASE-X adapter is ever written.
* **`GTR12_UPARA` is optional.** It is instantiated only for protocols
  needing runtime CSR access (all USB3 configs). 10GBASE-R, JESD204B
  and custom 8b/10b work from init-only CSR writes.

CSR contents are generated from a TOML file, and TOML→CSR tooling
already exists in the build system; sweeping TOML input to decode CSR
semantics is possible but was not pursued.

## 7 Series Bulk IO backend
This backend implements 8b/10b line encoding in the fabric, while wrapping
the IO SERDES blocks and other necessary elements to create a bulk IO
cluster. The various loopback modes of the cluster have been implemented
and tested on hardware. PRBS modes have also been implemented either in normal
mode or in loopback. Polarity inversion and the choice of reference clock
speed are also possible. Variable data widths however, have not been 
implemented, nor alternative encoding schemes. These constraints are enforced
through VHDL assertions using both the `assert` keyword and nsl_synthesis.assertion.

While this backend targets 7 Series Xilinx FPGAs, a rewrite of the multi_pll
block could allow this to be portable across any backend implemented in
the rest of the nsl library--The only architecture-specific components are
the clock buffers used in the design (BUFR and BUFIO). 

## GTPE2 backend
This wraps the `GTPE2_COMMON` and `GTPE2_CHANNEL` primitives. One
`GTPE2_COMMON` primitive is instantiated per cluster whereas one channel
corresponds to one lane. Therefore, the cluster configuration instantiates
one `GTPE2_CHANNEL` per lane. The common block contains the PLL's used by one
or more channels (see UG482).

Various features have been implemented thus far although in a somewhat
limited use-case for now. Features include:

* Using any reference clock pin (east, west, etc.)
* Use up to all four lanes in the quad (each with their own configuration)
* 8B/10B encoding (built-in feature of the GTP transceiver)
* Polarity inversion
* Loopback configuration (any mode)
* Integrated reset state machines (for `GTPE2_COMMON` and `GTPE2_CHANNEL`)
* Configuration-based PLL0/1 routing from `GTPE2_COMMON` to the corresponding
  lane (one or more lanes can use the same PLL output)
* Automatic resolution of PLL/MMCM parameters given the user-specified reference
  clock frequency, PLL frequency, and line rate
* Variable data width on user-end (automatic placement of gearboxes and MMCM
  depending on the data width)
* Automatic alignment management
* PRBS encoding through the built-in generator and checker

Some features still remain to be implemented:

* For now all lanes share the same clocking scheme. This can be extended to ensure that
  each lane manages its own rate for the case where one lane may need to run at a
  different speed than the other.
* Alignment requires the protocol to indicate to the cluster when the incoming
  data is valid. This could be improved by passing the alignment words as a configuration
  so that no sideband signals are required for alignment.
* Other encoding schemes such as 64B/66B (supported natively by the GTP transceiver)
* APB to DRP bridge
* More flexible clocking scheme. Currently assumptions are made regarding the clock rate.
  The clock rate is automatically calculated based on user-side data width and GTP
  interface data width. The elastic buffer inside the GTP transceiver crosses the recovered
  clock domain for the user, so `TXOUTCLK2` is the only clock currently being used and both
  lane clock outputs present it. Future implementations may desire to separate the RX path
  from the TX path, in which case the two outputs become distinct.

The current implementation has been tested on hardware along with the SGMII adapter and driver.
Various data rates work, along with various PLL configurations.

## GTHE4 backend
This wraps one `GTHE4_CHANNEL` per lane and, when the lanes run from
the quad PLL, one `GTHE4_COMMON`. It carries 1000BASE-X and SGMII,
CUFF, raw words, test patterns, and USB 3 Gen 1 through the sideband.
See UG576; the header of `transceiver_cluster_gthe4` has the lane
options, the status bits and the register map.

* The VCO frequency of `plls(0)` picks the PLL: QPLL0 from 9.8 GHz on,
  the PLL of each channel below. AMD supports the channel PLL only
  with the calibration block of its wizard, which is not there: prefer
  the quad PLL.
* All lanes run at one line rate, 12.5 Gb/s at most.
* `ENCODING_PRBS`, `ENCODING_RAW` and `ENCODING_8B10B`, the latter
  through the codec of the channel. The comma is K28.5. The clock
  correction sequence (1, 2 or 4 bytes) comes from `sync_t`.
* The attributes come from `transceiver_config_gthe4`, whose functions
  were compared with the output of AMD's wizard over line rates,
  widths, encodings and equalizers.
* The transmit clock comes from the programmable divider of the
  transmitter and one `BUFG_GT`: no MMCM. A lane with clock correction
  receives on it.
* `pipe_sideband` gives a lane the controls and statuses of
  `transceiver_sideband`, those of the GTXE2 backend, and three more:
  the reset of the receiver, its termination and the hold of its clock
  recovery. `receiver_detect` adds the detection of a receiver. UG576
  describes it for PCI Express, but the PCI Express mode
  (`PCS_PCIE_EN`) stays off: with it the decoder gives EDB for every
  code group it rejects instead of the ten bits received, and the USB 3
  PIPE adapter, outside nsl, cannot recognise LFPS. The detection
  answers without it, with a receiver present, on an XCAU15P.
* The clock recovery is held (`RXCDRHOLD`) when the sideband asks for
  it, which the USB 3 PIPE adapter, outside nsl, does while no data
  comes in. Left free on an idle line it failed two USB 3 trainings out
  of three on an XCAU15P, more than one symbol in ten in error; held,
  none out of 40.
  The attribute `RXCDR_HOLD_DURING_EIDLE` gives the same result, but
  takes the squelch alone, and UG576 p213 advises against it on lossy
  channels.
* The termination has no port. The backend writes `RX_CM_SEL` (address
  0x61, bits 1:0) through the dynamic reconfiguration port, sharing it
  with the configuration bus.
* The out of band detector runs on the stable clock divided to
  6.67 MHz at most, like that of the GTXE2 backend.

Two choices need an explanation:

* **The receiver of a `spread_spectrum` lane works on 2 bytes.** With 4
  bytes the channel adds one clock correction sequence at most for each
  group of them, whatever its length. The USB 3 transmitter may hold
  four pairs of SKP back during a packet (USB 3.2 6.4.3): the elastic
  buffer then empties when the far end runs slow. With 2 bytes inside,
  `RXUSRCLK` runs at twice `RXUSRCLK2` (UG576 table 4-48), through one
  more `BUFG_GT`, and every pair counts. Simulation with AMD's model, at
  -5000 ppm and groups of 3 or 4 pairs: one packet in three lost with
  4 bytes, none with 2 bytes and the latencies below.
* **`CLK_COR_MIN_LAT` and `CLK_COR_MAX_LAT` are 18 and 22 for such a
  lane**, above the wizard's 11 and 14: the buffer needs the margin at
  the longest interval between two groups. In the same simulation 13
  and 16 lose one packet in two, 16 and 20 lose one in a hundred at
  -5250 ppm, 18 and 22 none.

Not there: 64B/66B and the other codecs of the channel, one line rate
per lane, spread spectrum on the transmitter (UG576 p57 to 58 has the
method), the calibration block of the channel PLL.

State: SGMII ran on hardware with the version before the quad PLL, the
configuration bus and the sideband came in. The present one was checked
with AMD's simulation model (PLL, resets, data in both directions with
a frequency offset, receiver detection, USB 3 training up to U0), and
passes timing in an XCAU15P-2. It has not run on a board yet.

## GTXE2 backend
This wraps one `GTXE2_COMMON` and one `GTXE2_CHANNEL` per lane, on the
series 7 parts that have GTX quads (Kintex-7, Zynq-7000 from the 7030
up). It started as a backend for exploring a link, and now also
carries 8b/10b protocols with an independent clock on each end, USB
3 Gen 1 first:

* Lanes run from the quad PLL only, at one line rate, with an output
  divider of 1 or 2: the receiver CDR setting depends on the divider,
  and the backend only has the vendor's values for those two.
* Lanes carry `ENCODING_PRBS`, from the channel's own generator and
  checker (orders 7, 15, 23 and 31), `ENCODING_RAW` 32-bit words, or
  `ENCODING_8B10B` words through the channel's codec, `data_byte_count`
  4. An 8b/10b lane aligns on one comma byte (K28.1, K28.5 or K28.7,
  the channel matching the seven comma bits they share), takes no idle
  pattern (the channel takes a word every cycle), and gets the
  receiver CDR setting for a far end with spread-spectrum clocking
  (UG476 table 4-18; the divider 2 row is listed up to 3 Gb/s only,
  and is used at 5 Gb/s too, where USB 3 Gen 1 runs with it).
* The transceiver attributes are those the vendor's IBERT example
  design sets for such rates, generated from it rather than from the
  transceiver wizard.
* A lane without a clock-correction sequence presents its transmit
  clock (its `TXOUTCLK`) and its receive clock (its recovered
  `RXOUTCLK`), two global buffers, so the far end needs no relation to
  the local reference. An 8b/10b lane with one receives on its
  transmit clock: `CLK_COR_SEQ_1_*` come from the pattern and its K
  flags, the elastic buffer runs in its full address mode and adds or
  removes the sequence, and the lane presents its transmit clock as
  its receive clock.
* An 8b/10b lane takes a PIPE-like sideband in `tx_m.control`
  (electrical idle, power down, polarity, loopback, per-byte 8b/10b
  bypass, post-cursor override, elastic buffer reset, reset of the
  receiver) and reports in `rx_m.status` (PHYSTATUS, RXSTATUS,
  RXVALID, buffer status, clock correction count, reset done). The
  termination and the clock recovery hold of the receiver are not
  there. `receiver_detect` adds the detection of a receiver
  (TXDETECTRX in P1, the answer in RXSTATUS with PHYSTATUS). UG476
  describes it for PCI Express, but the PCI Express mode
  (`PCS_PCIE_EN`) stays off, as in the GTHE4 backend: it would also
  change the decoder and the use of TXCHARDISPMODE, which carries two
  bits of each bypassed code group. Its out of band detector is on and
  `rx_m.elec_idle` is the squelch. The detector runs on CLKRSVD[0], the
  stable clock divided to 6.67 MHz at most: UG476 equation 4-1 asks for
  it with the 50 ns half periods of the USB 3.0 LFPS, and the reference
  clock of the PLL is too fast. The layout is in the architecture.

The configuration bus carries the DRP of every channel and of the
common block, and registers for the channel ports a link is explored
with at run time: per-direction resets, polarity, loopback, transmit
driver (swing, pre- and post-cursor), equalizer (LPM or DFE), the
overrides and holds of the adaptation loops, the adaptation monitor,
CDR hold and eye scan reset; and status: reset done, quad PLL lock,
buffer status, monitor output. A DRP access holds the bus until the
port answers. The map is documented in the architecture.

The transmit driver starts at the swing and post-cursor emphasis the
closest to `analog_t.tx_swing_mv` and `tx_preemphasis_db`, at the
vendor defaults where they are 0, and is set through the
configuration bus from there. The rest of `analog_t` reaches no
primitive input.


`cuff_adapter` bridges `nsl_cuff.protocol.cuff_code_vector` (10-bit
8b/10b words) onto the lane records, using
`nsl_line_coding.ibm_8b10b` to decode on the way in and encode on the
way out, at `data_byte_count = 1`. It exists because CUFF currently
runs on Spartan-6/7 `ISERDES2`/`OSERDES2` — a basic 10:1 IO serdes
that caps the achievable rate — and a real transceiver should take it
higher. The stated first milestone is a working design at 1.25 Gb/s
before anything faster.

`sgmii_adapter` bridges the interface of a `nsl_mii.sgmii` entity to
the cluster interface. This passes all the control signals and the data
to the cluster for serialization. One adapter can handle multiple lanes
although the data is assumed to be one byte wide. 

## Gaps and next steps

Functional gaps, roughly in dependency order:

1. **No CSR init path.** The backend wires UPAR but nothing writes it.
   Each adapter needs a CSR init ROM holding the address/value subset
   for its protocol, refclk, PLL and rate. The next analysis pass is
   correlating the varying CSR addresses against the configuration
   axes (refclk source, PLL, rate, protocol, polarity, lane).
2. **`dynamic_reconfig.apb_arbiter` has no implementation.** Only the
   component declaration exists. It is needed as soon as more than one
   adapter in a cluster wants CSR access.
3. **No backend has simulation coverage.**
   `tests/transceiver/cuff_adapter` exercises `lane`, `cluster` and
   `cuff` under GHDL, but every backend instantiates a vendor
   primitive the simulator cannot see: `GTR12_QUADB` has no
   simulation model at all, and the two Xilinx backends reach their
   channel through `library unisim`, whose sources this repository
   only copies out of an ISE 14.7 installation. Compiling them needs
   either a synthesis project under `example/` on a real part, or the
   conversion to local `BOX_TYPE` component declarations that every
   other NSL vendor primitive uses.
4. **`cuff_adapter` ignores flow control.** It drives `tx.valid` to a
   constant `'1'`, never inspects `tx_s_i.ready`, and never inspects
   `rx_m_i.valid`. This matches CUFF's word-per-cycle contract only if
   the transceiver's elastic FIFOs never assert back-pressure; it
   needs either a justification comment or real handshaking.
5. **`lane.config_t` fields are declared but unenforced** by the GW5A
   backend: `polarity_invert_*`, `loopback`, `sync` and `analog` reach
   no primitive input, consistent with the finding that these are
   CSR-driven — but the backend currently accepts a config requesting
   them and silently does nothing.
6. **Agilex 5 is unstarted.** The portable contract has been
   validated against GW5A, GTPE2 and GTHE4, which are all 8b/10b
   quads of the same general shape. An Altera primitive is the next
   real test of its portability.
7. **The GTPE2 backend hardcodes `sync_t`.** `analog_t` reaches no
   primitive input, and none of the comma, clock-correction or idle
   patterns a lane configures reach one either: `ALIGN_MCOMMA_VALUE`,
   `ALIGN_PCOMMA_VALUE`, `CLK_COR_SEQ_1_*` and `CLK_COR_SEQ_2_*` are
   written as literals, and the literals are the 1000BASE-X ordered
   sets (K28.5 then D16.2 or D21.5). Any lane that is not SGMII will
   align and rate-match on the wrong patterns while `is_valid()`
   accepts its configuration. The GTXE2 and GTHE4 backends take
   `CLK_COR_SEQ_1_*` from the pattern and its K flags, and reject a
   comma or an idle pattern they cannot honour.
