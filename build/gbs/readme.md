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

For partial reconfiguration with gbs (`dfx:` root partitions, Vivado), the
plugin generates the logic around a reconfigurable partition from its
description, so that neither the static design nor the modules have to
write it: decoupler, its control registers, and the conversion between
NSL records and the flat ports a black box needs.

The description is the file the platform names as `file` of the
partition. gbs reads its `region`, the plugin its `interface`:

```yaml
# accelerator.dfx.yaml
region:
  - SLICE_X38Y60:SLICE_X47Y119
interface:
  entity: accel_rp        # what the static design instantiates
  library: accel          # library of the generated units and of the modules (default work)
  module: accel_module    # entity every module implements (default <name>_module)
  control: bus            # where the control registers go: bus (default), signal, none
  ports:                  # directions seen from the module
    in:   {axi4-stream: in, bytes: 3, last: true}
    out:  {axi4-stream: out, bytes: 3, last: true}
    irq:  out             # std_ulogic
    mode: in 4            # std_ulogic_vector(3 downto 0)
    irq_n:  {direction: out, rest: 1}
    status: {direction: out, width: 8, rest: "10100101"}
```

The map form of a port gives its `direction`, its `width` for a
`std_ulogic_vector` (`type` may be given too:
`{type: std_ulogic_vector, direction: in, width: 4}`), and for an output
its `rest`: what the static design reads on it while the module is
decoupled, 0 by default. `rest` is a string of bits, most significant
first, as wide as the port, or a natural number (`rest: 0xA5`). It is an
error on inputs, which are not gated (the module is in reset), and with
`control: none`, which has no decoupler.

With library `work`, the default, the units go where the sources of the
root partitions of a project go: modules can be sources of the project
(its `root`, see `reference` in the gbs documentation) rather than a
library.

Stream options are those of `nsl_amba.axi4_stream.config()`: `bytes`,
`last`, `keep`, `strobe`, `ready` (default true), `user`, `id`, `dest`.

More keys:

- `name`: prefix of the other generated units, default the entity name.
- `clock`, `reset`: names of the clock and active-low reset ports of the
  entity and the module, default `clock_i` and `reset_n_i`.
- `entity` may be `lib.name`: the entity is then generated into library
  `lib`, the others into `library`. This puts the partition in place of an
  entity of another library, such as a unit of a CPU core, whose ports the
  description then repeats. `library` is then needed, and may not be `work`:
  in `lib`, `work` would name `lib`.

Declare it as a repository, in the platform project and in module projects:

```yaml
repositories:
  - path: accelerator.dfx.yaml     # or the platform package, platform.zip
    loader: nsl-dfx-partition
```

It adds four partitions, each named after the unit it has:

- `accel.accel_rp`: entity `accel_rp`, which the static design
  instantiates. Ports: the clock, the reset, those of `control` (below),
  then those of the module. It holds the reconfigurable cell, instance
  `rm`, and around it, unless `control` is `none`, the decoupler. The
  plugin tells gbs the entity of `rm` (`BuildContext.dfx_cell_register()`):
  the platform needs no `instance` for the partition, gbs finds the cell by
  it. An `instance`, if given, is `<instance of accel_rp>/rm`.
- `accel.accel_rp_rm`: entity `accel_rp_rm`, the reconfigurable cell and
  top of module builds: flat ports to records, around the module.
- `accel.accel_rp_control`: entity `accel_rp_control`, the control
  registers. Ports `clock_i`, `reset_n_i`, `ctrl_i`/`ctrl_o` (AXI4-Lite,
  generic `ctrl_config_c`), `decouple_o`, `decoupled_i`.
- `accel.accel_rp_pkg`: package `accel_rp_pkg`, with the stream
  configurations (`<port>_config_c`) and the components of the others.

`control` selects where the control registers are:

| `control` | Ports of the entity | Use |
|-----------|---------------------|-----|
| `bus` | `ctrl_i`/`ctrl_o` (AXI4-Lite), `decoupled_o` | The entity has the registers; connect the bus. |
| `signal` | `decouple_i`, `decoupled_o` | Instantiate `accel_rp_control` elsewhere, or drive decoupling from other logic. |
| `none` | none | No decoupler: instantiate `accel_rp_control` and make the partition safe to reconfigure by other means, such as software that stops using it. |

The module entity has the clock and reset ports (`clock_i`, `reset_n_i` by
default), and for each port of the interface:

- `axi4-stream`, in: `<name>_i : master_t`, `<name>_o : slave_t`; out:
  `<name>_o : master_t`, `<name>_i : slave_t`
- `std_ulogic` and `std_ulogic_vector(width-1 downto 0)`: `<name>_i` or
  `<name>_o`

Generics need defaults, none are set. With a decoupler, the module is held
in reset while decoupled.

Control registers, 32 bits:

| Offset | Content |
|--------|---------|
| 0x0 | bit 0: write 1 to decouple (`decouple_o`), 0 to couple. Reads `decoupled_i`: with the generated decoupler, 1 until the module is out of reset and coupled again (Linux `xlnx,pr-decoupler`). |
| 0x4 | Platform ID: USR_ACCESS of the running bitstream, which gbs sets to the USERID of the platform. A partial bitstream fits if its header has the same `UserID`. |

The device has one USR_ACCESS primitive: in a design with several
partitions, set generic `platform_id_c` to false on the control registers of
all but one (on the entity in `bus` mode, on `<name>_control` otherwise).
Their register 0x4 reads 0; the platform ID is that of the other one.

While decoupled, streams are cut by `nsl_isolation.decoupler.axi4_stream_decoupler`,
and plain outputs of the module read their `rest` value (default 0) through
`nsl_isolation.decoupler.signal_decoupler`. Plain inputs pass: the module is
in reset.

The generated units instantiate the NSL components of the project
(`nsl_isolation.decoupler`, `nsl_amba.packer`, `nsl_amba.axi4_mm`,
`nsl_xilinx.usr_access`) rather than copying them: changing those changes
what is built.

The module is instantiated through a component. Generating into the library
of the modules lets every tool bind it: Vivado also finds the entity in
another library, GHDL does not.
