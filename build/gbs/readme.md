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

For partial reconfiguration with gbs (`dfx:` output groups, Vivado), the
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
  library: accel          # library of the generated units, that of the modules
  entity: accel_rp        # black box, flat ports
  module: accel_module    # entity every module implements (default <entity>_module)
  ports:                  # directions seen from the module
    in:   {type: axi4-stream, direction: in, bytes: 3, last: true}
    out:  {type: axi4-stream, direction: out, bytes: 3, last: true}
    irq:  {type: std_ulogic, direction: out}
    mode: {type: std_ulogic_vector, direction: in, width: 4}
```

Stream options are those of `nsl_amba.axi4_stream.config()`: `bytes`,
`last`, `keep`, `strobe`, `ready` (default true), `user`, `id`, `dest`.

Declare it as a repository, in the platform project and in module projects:

```yaml
repositories:
  - path: accelerator.dfx.yaml     # or the platform package, platform.zip
    loader: nsl-dfx-partition
```

It adds three partitions to the library of the interface, each named after
the unit it has:

- `accel.accel_rp_pkg`: package `accel_rp_pkg`, with the stream
  configurations (`<port>_config_c`), the component of the module and that
  of the black box.
- `accel.accel_rp_shell`: entity `accel_rp_shell`, for the static design.
  Ports `clock_i`, `reset_n_i`, `ctrl_i`/`ctrl_o` (AXI4-Lite, generic
  `ctrl_config_c`), `decoupled_o`, then those of the module. It holds the
  decoupler and the partition, instance `rp`: the DFX `instance` of the
  partition is `<shell instance>/rp`.
- `accel.accel_rp`: entity `accel_rp`, the top of module builds: flat ports
  to records, around the module.

The module entity has ports `clock_i`, `reset_n_i`, and for each port of the
interface:

- `axi4-stream`, in: `<name>_i : master_t`, `<name>_o : slave_t`; out:
  `<name>_o : master_t`, `<name>_i : slave_t`
- `std_ulogic` and `std_ulogic_vector(width-1 downto 0)`: `<name>_i` or
  `<name>_o`

Generics need defaults, none are set. The module is held in reset while
decoupled.

Control registers of the shell, 32 bits:

| Offset | Content |
|--------|---------|
| 0x0 | bit 0: write 1 to decouple, 0 to couple. Reads 1 until the module is out of reset and coupled again (Linux `xlnx,pr-decoupler`). |
| 0x4 | Platform ID: USR_ACCESS of the running bitstream, which gbs sets to the USERID of the platform. A partial bitstream fits if its header has the same `UserID`. |

While decoupled, streams are cut by `nsl_amba.decoupler.axi4_stream_decoupler`,
and outputs of the module read 0.

The generated units instantiate the NSL components of the project
(`nsl_amba.decoupler`, `nsl_amba.packer`, `nsl_amba.axi4_mm`,
`nsl_xilinx.usr_access`) rather than copying them: changing those changes
what is built.

The module is instantiated through a component. Generating into the library
of the modules lets every tool bind it: Vivado also finds the entity in
another library, GHDL does not.
