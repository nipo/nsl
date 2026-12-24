# GBS Plugin: NSL Tree Loader

This plugin allows GBS to load NSL tree repositories, which use Makefiles to define library structure and dependencies.

## Installation

```bash
pip install -e .
```

## Usage

In your project file:

```yaml
repositories:
  - path: /path/to/nsl
    loader: nsl-tree
```

## NSL Structure

- `lib/` contains libraries
- Each library directory contains a Makefile that defines packages (partitions)
- Each package directory contains a Makefile with:
  - `vhdl-sources`: VHDL source files
  - `verilog-sources`: Verilog/SystemVerilog source files
  - `deps`: Dependencies on other packages (format: `library.package`)

## DFX partitions

Partial reconfiguration (gbs `dfx:` root partitions, Vivado) has two
sides:

- The **reconfigurable partition (RP)**: the slot in the static design.
  Your top instantiates it like any entity, and it stays in place while
  modules come and go.
- The **reconfigurable modules (RM)**: what you write, one per function
  that can be loaded into the slot (an adder, a subtractor...).

Making every RM fit the RP is this plugin's job. From a description of
the interface, it generates the RP entity and everything between it and
your module: stream gates that close at packet boundaries, AXI4-MM
gates that close at transaction boundaries, plain-output gates, a sequencer that holds the module in reset while it is
reconfigured, optional control registers, and the conversion between NSL
records and the flat ports Vivado needs at a reconfigurable cell.

```
 static design (yours)
 +------------------------------------------------------------------+
 |  top                                                             |
 |   +------------------------------------------------------------+ |
 |   | accel : accel_rp          RP, generated                    | |
 |   |                                                            | |
 |   |  control regs -> sequencer (reset, gate control)           | |
 |   |                                                            | |
 |   |          +--------------------------------------+          | |
 |  -+-> gate --+-> rm : accel_rp_rm  cell, generated -+-> gate --+-+->
 |   |          |     +----------------------------+   |          | |
 |   |          |     | accel_module   RM, yours   |   |          | |
 |   |          |     +----------------------------+   |          | |
 |   |          +--------------------------------------+          | |
 |   +------------------------------------------------------------+ |
 +------------------------------------------------------------------+
```

### Your job

1. **Describe the interface** in the partition file, next to the
   region gbs reads:

   ```yaml
   # accelerator.dfx.yaml
   region:
     - SLICE_X38Y60:SLICE_X47Y119
   interface:
     library: accel          # library of the generated units and of the RMs (default work)
     entity: accel_rp        # the RP, what your top instantiates
     module: accel_module    # the entity every RM implements (default <name>_module)
     ports:                  # directions seen from the RM
       in:  {axi4-stream: in, bytes: 3, last: true, decoupled: hold}
       out: {axi4-stream: out, bytes: 3, last: true, decoupled: hold}
       regs: {axi4-mm: slave, address_width: 12, data_bus_width: 32}
       irq: out              # std_ulogic
   ```

   Every stream says what its gate does while closed, with no default:
   see [Policies](#policies).

2. **Write the RMs.** Each one is an entity named after `module`, in
   `library`, with NSL record ports: the clock, the reset, then one or
   two ports per interface port. Each RM is a gbs partition of its own:

   ```vhdl
   library nsl_amba;

   entity accel_module is
     port (
       clock_i   : in  std_ulogic;
       reset_n_i : in  std_ulogic;
       in_i      : in  nsl_amba.axi4_stream.master_t;
       in_o      : out nsl_amba.axi4_stream.slave_t;
       out_o     : out nsl_amba.axi4_stream.master_t;
       out_i     : in  nsl_amba.axi4_stream.slave_t;
       regs_i    : in  nsl_amba.axi4_mm.master_t;
       regs_o    : out nsl_amba.axi4_mm.slave_t;
       irq_o     : out std_ulogic);
   end entity;
   ```

   Stream and AXI4-MM configurations are in the generated package:
   `accel.accel_rp_pkg.in_config_c`. Generics are allowed if they have
   defaults; none are set.

3. **Instantiate the RP** in the static design. With the default
   `control: bus`, it has an AXI4-Lite port for its control registers:

   ```vhdl
   accel : entity accel.accel_rp
     port map (
       clock_i => clock_s, reset_n_i => reset_n_s,
       ctrl_i => ctrl_m_s, ctrl_o => ctrl_s_s, decoupled_o => open,
       in_i => tx_s.m, in_o => tx_s.s,
       out_o => rx_s.m, out_i => rx_s.s,
       regs_i => regs_m_s, regs_o => regs_s_s,
       irq_o => irq_s);
   ```

4. **Declare the file as a repository**, in the platform project and in
   module projects, and name a reference RM in the platform's `dfx:`
   section (see the gbs documentation):

   ```yaml
   repositories:
     - path: accelerator.dfx.yaml     # or the platform package, platform.zip
       loader: nsl-dfx-partition
   ```

5. **In Linux, use the NSL bridge driver** (`nsl_isolation/decoupler/linux`,
   compatible `"nsl,dfx-decoupler"`) for the control registers, in the
   overlay that describes the FPGA region. It waits for the RP to be
   decoupled before the bitstream is loaded, and gives up cleanly (see
   below).

That is all, as long as your RM is fine with being reset at any time
between packets and transactions: packets the RM has taken and not
answered yet are lost when it is swapped. If it is not, use the shutdown
handshake below.

### What happens on a swap

Software writes 1 to the decouple register, waits for the decoupled bit,
loads the partial bitstream, then writes 0. Meanwhile:

1. With `shutdown: true`, the RM is asked to finish its work, and the
   sequencer waits for its acknowledge.
2. Gates of the inputs of the RM close: streams at the next packet
   boundary (after a beat with last, or at once between packets), slave
   ports once their transactions complete. Nothing is ever cut.
3. Then gates of its outputs close, the same way: output streams,
   master ports. Inputs first, so that a pipelined RM finishes the
   packet it is receiving before its outputs close.
4. The RM is held in reset; plain outputs read their `rest` value.
5. On release, the reset is lifted first, then the gates open.

There is no timeout in the hardware: a sender that never ends its
packet, or an RM that never acknowledges, keeps the RP coupled. Software
decides how long to wait, then writes 0 to give up: before the decoupled
bit is set, that cancels, the RM goes on untouched. The NSL driver does
this after `nsl,timeout-ms` (1000 by default), and the bitstream load
fails with `-ETIMEDOUT`.

### Policies

What a closed stream gate does with what comes from upstream depends on
what surrounds the RP, so each stream says it, `decoupled: hold` or
`decoupled: drop`, with no default:

- `hold`: upstream waits (valid and ready low). For a sender that can
  wait, when nothing may be lost.
- `drop`: upstream packets are taken and discarded, whole. For a sender
  that cannot wait (a live source), when the receiver tolerates missing
  packets.

AXI4-MM ports have a fixed policy:

- slave port (`axi4-mm: slave`, a master outside): requests are answered
  at once with SLVERR, read data 0. A CPU never waits on the RP, but its
  access traps: software must not access the RM while it is decoupled.
- master port (`axi4-mm: master`, the RM is a master): its requests wait,
  it is reset anyway.

An RM with a slave port must go on serving it after acknowledging a
shutdown: requests started then complete before its gate closes.

### Shutdown handshake (optional)

With `shutdown: true`, the RM gets two more ports, after the reset:

```vhdl
shutdown_i     : in  std_ulogic;  -- please stop
shutdown_ack_o : out std_ulogic;  -- stopped, nothing in flight
```

Its contract:

1. once `shutdown_i` is high, start no new packet;
2. finish everything already started, answers included;
3. then hold `shutdown_ack_o` high (until reset).

A stateless RM can acknowledge at once (`shutdown_ack_o <= shutdown_i`).
A store-and-forward RM acknowledges when it is idle:

```vhdl
in_o <= accept(config_c, r.state = ST_IDLE and shutdown_i = '0');
shutdown_ack_o <= to_logic(r.state = ST_IDLE and shutdown_i = '1');
```

Shutdown may fall again before the RM is decoupled (software gave up):
the RM then goes on. An RM that never acknowledges keeps the RP coupled
until software gives up.

### Reference

Interface keys:

| Key | Default | Meaning |
|-----|---------|---------|
| `entity` | required | The RP entity. May be `lib.name` (below). |
| `ports` | required | Interface ports, directions seen from the RM. |
| `library` | `work` | Library of the generated units and of the RMs. |
| `module` | `<name>_module` | Entity every RM implements. |
| `name` | `entity` | Prefix of the other generated units. |
| `control` | `bus` | Where decoupling is driven from: `bus`, `signal`, `none`. |
| `shutdown` | false | Give RMs the shutdown handshake. |
| `clock`, `reset` | `clock_i`, `reset_n_i` | Clock and active-low reset port names, of the RP and the RMs. |

Ports, short and map forms:

- `in` / `out`: `std_ulogic`; `in 4` / `out 4`: `std_ulogic_vector(3 downto 0)`
- `{direction: out, width: 8, rest: "10100101"}`: `rest` is what the
  static design reads on an output while the RM is decoupled, 0 by
  default: a string of bits, most significant first, or a natural
  (`rest: 0xA5`). Not for inputs, which are not gated (the RM is in
  reset). `type` may be given: `{type: std_ulogic_vector, direction: in, width: 4}`.
- `{axi4-stream: in, bytes: 3, last: true, decoupled: hold}`: options of
  `nsl_amba.axi4_stream.config()`: `bytes`, `last`, `keep`, `strobe`,
  `ready` (default true), `user`, `id`, `dest`. Without `last`, every
  beat is a packet. `decoupled`, `hold` or `drop`, is required unless
  `control: none`, where it is refused.
- `{axi4-mm: slave, address_width: 12, data_bus_width: 32}`: the RM is a
  slave (or `master`), options of `nsl_amba.axi4_mm.config()`:
  `address_width`, `data_bus_width` (required), `user_width`, `id_width`,
  `max_length` (1, AXI4-Lite, by default), `size`, `region`, `qos`,
  `cache`, `burst`, `lock`. Only the signals the configuration has cross
  the cell, named as the NSL packers name them (`regs_awaddr`...).

RM ports, after `clock_i` and `reset_n_i` (and the shutdown pair):

- `axi4-stream` in: `<name>_i : master_t`, `<name>_o : slave_t`; out:
  `<name>_o : master_t`, `<name>_i : slave_t`
- `axi4-mm` slave: `<name>_i : nsl_amba.axi4_mm.master_t`, `<name>_o :
  slave_t`; master: `<name>_o : master_t`, `<name>_i : slave_t`
- `std_ulogic`, `std_ulogic_vector(width-1 downto 0)`: `<name>_i` or `<name>_o`

The RP has the clock, the reset, the ports of `control`, then the same
ports as the RM:

| `control` | Extra RP ports | Use |
|-----------|----------------|-----|
| `bus` | `ctrl_i`/`ctrl_o` (AXI4-Lite), `decoupled_o` | The RP has the control registers; connect the bus. |
| `signal` | `decouple_i`, `decoupled_o` | Instantiate `<name>_control` elsewhere, or drive decoupling from other logic. |
| `none` | none | No gates, no sequencer: the design makes the partition safe to reconfigure by other means, such as software that stops using it. No `rest`, `decoupled` or `shutdown` then. |

Generated units, each a gbs partition named after it (here with
`library: accel`, `entity: accel_rp`):

- `accel.accel_rp`: the RP. Inside: the reconfigurable cell, instance
  `rm`, and around it, unless `control: none`, the gates and the
  sequencer. The plugin tells gbs the entity of `rm`
  (`BuildContext.dfx_cell_register()`), so the platform needs no
  `instance` for the partition. If given, it is `<instance of accel_rp>/rm`.
- `accel.accel_rp_rm`: the reconfigurable cell, top of module builds: a
  wrapper converting flat ports to records around your RM. Despite the
  name, this is not your RM, it is the black box your RM is placed in.
- `accel.accel_rp_control`: the control registers. Ports `clock_i`,
  `reset_n_i`, `ctrl_i`/`ctrl_o` (AXI4-Lite, generic `ctrl_config_c`),
  `decouple_o`, `decoupled_i`.
- `accel.accel_rp_pkg`: package with the stream and AXI4-MM
  configurations (`<port>_config_c`) and the components of the others.

Control registers, 32 bits:

| Offset | Content |
|--------|---------|
| 0x0 | bit 0: write 1 to decouple (`decouple_o`), 0 to couple. Reads `decoupled_i`: 1 once decoupled, until the RM is out of reset and coupled again. The programming model of Linux `xlnx,pr-decoupler`, which does not wait for the decoupled bit: use the NSL driver, `nsl,dfx-decoupler`. |
| 0x4 | Platform ID: USR_ACCESS of the running bitstream, which gbs sets to the USERID of the platform. A partial bitstream fits if its header has the same `UserID`. |

The device has one USR_ACCESS primitive: in a design with several
partitions, set generic `platform_id_c` to false on the control registers of
all but one (on the RP in `bus` mode, on `<name>_control` otherwise).
Their register 0x4 reads 0.

Notes:

- With library `work`, the default, the units go where the sources of
  the root partitions of a project go: RMs can be sources of the project
  rather than of a library.
- `entity: lib.name` generates the RP into library `lib`, the others into
  `library`. This puts the partition in place of an entity of another
  library, such as a unit of a CPU core, whose ports the description then
  repeats. `library` is then needed, and may not be `work`: in `lib`,
  `work` would name `lib`.
- The generated units instantiate the NSL components of the project
  (`nsl_isolation.decoupler`, `nsl_amba.packer`, `nsl_amba.axi4_mm`,
  `nsl_xilinx.usr_access`) rather than copying them.
- The RM is instantiated through a component. Generating into the library
  of the RMs lets every tool bind it: Vivado also finds the entity in
  another library, GHDL does not.
