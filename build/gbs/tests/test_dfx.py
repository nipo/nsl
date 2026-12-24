"""Units generated around DFX reconfigurable partitions"""

import re
import zipfile

import pytest
import yaml

from gbs.plugin.nsl.dfx import vhdl
from gbs.plugin.nsl.dfx.description import Interface, InterfaceError, Mm, Stream
from gbs.plugin.nsl.dfx.repository import (DESCRIPTION_TYPE, PLATFORM_TYPE,
                                           DfxPartitionLoader)
from gbs.repository.loader import LoadError

INTERFACE = """
library: accel
entity: accel_rp
module: accel_core
ports:
  in:   {type: axi4-stream, direction: in, bytes: 3, last: true, decoupled: hold}
  out:  {type: axi4-stream, direction: out, bytes: 2, ready: false, user: 2, decoupled: drop}
  irq:  {type: std_ulogic, direction: out}
  mode: {type: std_ulogic_vector, direction: in, width: 4}
"""


def interface(text=INTERFACE, **changes):
    data = yaml.safe_load(text)
    if changes.get("control") == "none" and "ports" not in changes:
        # Without decoupler, streams have no policy
        for port in data["ports"].values():
            if isinstance(port, dict):
                port.pop("decoupled", None)
    data.update(changes)
    return Interface.parse({k: v for k, v in data.items() if v is not None})


# --- Description -------------------------------------------------------------------

def test_parse():
    i = interface()

    assert (i.library, i.entity, i.module) == ("accel", "accel_rp", "accel_core")
    assert [p.name for p in i.ports] == ["in", "out", "irq", "mode"]
    assert i.ports[1].stream == Stream(bytes=2, ready=False, user=2, decoupled="drop")
    assert i.ports[3].width == 4


def test_short_ports():
    i = interface(ports={"in": {"axi4-stream": "in", "bytes": 3, "last": True, "decoupled": "hold"},
                         "irq": "out", "mode": "in 4"})

    assert [(p.name, p.kind, p.direction, p.width) for p in i.ports] == [
        ("in", "axi4-stream", "in", 0), ("irq", "std_ulogic", "out", 0),
        ("mode", "std_ulogic_vector", "in", 4)]
    assert i.ports[0].stream.bytes == 3 and i.ports[0].stream.last


def test_library_defaults_to_work():
    i = interface(library=None)

    assert i.library == i.entity_library == "work"
    assert vhdl.partition_names(i)["rm"] == "work.accel_rp_rm"


def test_module_defaults_to_entity_name():
    assert interface(module=None).module == "accel_rp_module"


@pytest.mark.parametrize("changes, message", [
    (dict(library=None, entity="cpu.cfu"), "missing 'library'"),
    (dict(library="work", entity="cpu.cfu"), "may not be work"),
    (dict(ports={"a": "inout"}), "expected 'in', 'out'"),
    (dict(ports={"a": {"axi4-stream": "in", "direction": "in", "bytes": 1}}),
     "gives the direction"),
    (dict(entity="Accel"), "no valid name"),
    (dict(module="accel_rp_rm"), "name of a generated unit"),
    (dict(control="axi"), "'control' must be one of"),
    (dict(entity="a.b.c"), "no valid name"),
    (dict(clock="Clk"), "no valid name"),
    (dict(clock="mode_i"), "used twice: mode_i"),
    (dict(module="lib.core"), "no valid name"),
    (dict(ports={}), "non-empty mapping"),
    (dict(extra=1), "unknown keys: extra"),
    (dict(ports={"clock": {"type": "std_ulogic", "direction": "in"}}), "reserved"),
    (dict(ports={"a": {"type": "wishbone", "direction": "in"}}), "'type' must be"),
    (dict(ports={"a": {"type": "std_ulogic", "direction": "inout"}}), "seen from the module"),
    (dict(ports={"a": {"type": "std_ulogic", "direction": "in", "width": 2}}),
     "unknown keys for std_ulogic: width"),
    (dict(ports={"a": {"type": "std_ulogic_vector", "direction": "in"}}), "missing 'width'"),
    (dict(ports={"a": {"type": "std_ulogic_vector", "direction": "in", "width": 0}}),
     "positive"),
    (dict(ports={"a": {"type": "axi4-stream", "direction": "in"}}), "missing 'bytes'"),
    (dict(ports={"a": {"type": "axi4-stream", "direction": "in", "bytes": 1, "last": 1}}),
     "true or false"),
    (dict(ports={"a": {"type": "axi4-stream", "direction": "in", "bytes": 1,
                       "id": 16, "dest": 16}}), "24 bits"),
    (dict(ports={"a": {"direction": "in", "rest": 1}}), "'rest' is for outputs"),
    (dict(ports={"a": {"direction": "out", "width": 4, "rest": 16}}), "16 does not fit in 4"),
    (dict(ports={"a": {"direction": "out", "width": 4, "rest": "101"}}), "3 bits, the port 4"),
    (dict(ports={"a": {"direction": "out", "rest": "x"}}), "string of bits"),
    (dict(ports={"a": {"direction": "out", "rest": -1}}), "does not fit"),
    (dict(control="none", ports={"a": {"direction": "out", "rest": 1}}),
     "'rest' needs a decoupler"),
    (dict(timeout=10), "unknown keys: timeout"),
    (dict(shutdown="yes"), "'shutdown' must be true or false"),
    (dict(control="none", shutdown=True), "'shutdown' needs a decoupler"),
    (dict(ports={"a": {"axi4-stream": "in", "bytes": 1}}), "missing 'decoupled'"),
    (dict(ports={"a": {"axi4-stream": "in", "bytes": 1, "decoupled": "wait"}}),
     "'decoupled' must be hold or drop"),
    (dict(control="none", ports={"a": {"axi4-stream": "in", "bytes": 1, "decoupled": "hold"}}),
     "'decoupled' needs a decoupler"),
    (dict(ports={"shutdown_ack": "out"}), "reserved"),
    (dict(ports={"a": {"axi4-mm": "in", "address_width": 8, "data_bus_width": 32}}),
     "slave or master"),
    (dict(ports={"a": {"axi4-mm": "slave", "data_bus_width": 32}}),
     "missing 'address_width'"),
    (dict(ports={"a": {"axi4-mm": "slave", "address_width": 8, "data_bus_width": 24}}),
     "power of two"),
    (dict(ports={"a": {"axi4-mm": "slave", "address_width": 8, "data_bus_width": 32,
                       "max_length": 12}}), "'max_length' must be a power of two"),
    (dict(ports={"a": {"axi4-mm": "slave", "address_width": 8, "data_bus_width": 32,
                       "decoupled": "hold"}}), "unknown keys for axi4-mm: decoupled"),
    (dict(ports={"a": {"axi4-mm": "slave", "direction": "in", "address_width": 8,
                       "data_bus_width": 32}}), "gives the role"),
])
def test_parse_errors(changes, message):
    with pytest.raises(InterfaceError, match=message):
        interface(**changes)


def test_stream_config_and_fields():
    stream = Stream(bytes=2, ready=False, user=2, keep=True)

    assert stream.config() == ("nsl_amba.axi4_stream.config(bytes => 2, user => 2, "
                               "keep => true, ready => false)")
    assert [f for f, _, _ in stream.fields()] == ["tvalid", "tdata", "tkeep", "tuser"]


MM = """
library: accel
entity: accel_rp
ports:
  in:   {axi4-stream: in, bytes: 3, last: true, decoupled: hold}
  regs: {axi4-mm: slave, address_width: 8, data_bus_width: 32}
  out:  {axi4-stream: out, bytes: 3, last: true, decoupled: hold}
  dma:  {axi4-mm: master, address_width: 12, data_bus_width: 64, id_width: 2,
         max_length: 16, burst: true}
"""


def test_mm_config_and_fields():
    lite = Mm(address_width=8, data_bus_width=32)
    full = Mm(address_width=12, data_bus_width=64, id_width=2, max_length=16, burst=True)

    assert lite.config() == ("nsl_amba.axi4_mm.config(address_width => 8, "
                             "data_bus_width => 32)")
    assert full.config() == ("nsl_amba.axi4_mm.config(address_width => 12, "
                             "data_bus_width => 64, id_width => 2, max_length => 16, "
                             "burst => true)")
    assert [f for f, _, _ in lite.fields()] == [
        "awaddr", "awprot", "awvalid", "awready", "wdata", "wstrb", "wvalid", "wready",
        "bresp", "bvalid", "bready", "araddr", "arprot", "arvalid", "arready",
        "rdata", "rresp", "rvalid", "rready"]
    assert ("awlen", "out", 4) in full.fields() and ("rid", "in", 2) in full.fields()
    assert ("wdata", "out", 64) in full.fields() and ("wstrb", "out", 8) in full.fields()
    assert ("wlast", "out", None) in full.fields() and ("awburst", "out", 2) in full.fields()


def test_mm_ports_parse():
    i = interface(MM)

    regs, dma = i.ports[1], i.ports[3]
    assert (regs.kind, regs.direction, dma.direction) == ("axi4-mm", "in", "out")
    assert dma.mm == Mm(address_width=12, data_bus_width=64, id_width=2, max_length=16,
                        burst=True)
    assert [p.name for p in i.gated] == ["in", "regs", "out", "dma"]


def test_mm_module_and_black_box_ports():
    files = vhdl.files(interface(MM), "x.yaml")

    module = port_clause(files["accel_rp_pkg.vhd"], "accel_rp_module")
    assert ("regs_i", "in", "nsl_amba.axi4_mm.master_t") in module
    assert ("regs_o", "out", "nsl_amba.axi4_mm.slave_t") in module
    assert ("dma_o", "out", "nsl_amba.axi4_mm.master_t") in module
    assert ("dma_i", "in", "nsl_amba.axi4_mm.slave_t") in module
    component = port_clause(files["accel_rp_pkg.vhd"], "accel_rp_rm")
    assert component == port_clause(files["accel_rp_rm.vhd"], "accel_rp_rm")
    # Slave port: the static design is the master
    assert ("regs_awaddr", "in", "std_logic_vector(7 downto 0)") in component
    assert ("regs_rdata", "out", "std_logic_vector(31 downto 0)") in component
    # Master port: the module is
    assert ("dma_awid", "out", "std_logic_vector(1 downto 0)") in component
    assert ("dma_rlast", "in", "std_logic") in component
    assert not any(n.startswith("regs_awlen") for n, _, _ in component)


def test_mm_gates_and_packers():
    text = vhdl.files(interface(MM), "x.yaml")["accel_rp.vhd"]

    assert re.search(r"regs_gate : nsl_isolation\.decoupler\.axi4_mm_decoupler.*?"
                     r"policy_c => nsl_isolation\.decoupler\.MM_ERROR\).*?"
                     r"decouple_i => decouple_in_s,\s+closed_o\s+=> closed_in_s\(1\)",
                     text, re.S)
    assert re.search(r"dma_gate : nsl_isolation\.decoupler\.axi4_mm_decoupler.*?"
                     r"policy_c => nsl_isolation\.decoupler\.MM_HOLD\).*?"
                     r"decouple_i => decouple_out_s,\s+closed_o\s+=> closed_out_s\(1\)",
                     text, re.S)
    assert "closed_in_s     : std_ulogic_vector(0 to 1)" in text
    assert "closed_out_s    : std_ulogic_vector(0 to 1)" in text
    assert "in_count_c  => 2" in text and "out_count_c => 2" in text
    # The lite slave port has no IDs: the master packer gets empty ones
    assert re.search(r"regs_flat : nsl_amba\.packer\.axi4_mm_master_packer.*?"
                     r'bid\s+=> "",\s+rid\s+=> "",', text, re.S)
    assert re.search(r"dma_flat : nsl_amba\.packer\.axi4_mm_slave_packer", text)
    assert "nsl_amba.axi4_mm.config(address_width => 8, data_bus_width => 32)" in \
        vhdl.files(interface(MM), "x.yaml")["accel_rp_pkg.vhd"]


def test_mm_without_isolation():
    data = yaml.safe_load(MM)
    for port in data["ports"].values():
        port.pop("decoupled", None)
    text = vhdl.files(interface(yaml.safe_dump(data), control="none"), "x.yaml")["accel_rp.vhd"]

    assert "axi4_mm_decoupler" not in text
    assert "regs_rm_s.m <= regs_i;" in text and "dma_o <= dma_rm_s.m;" in text


# --- VHDL --------------------------------------------------------------------------------

def port_clause(text, unit):
    """Ports of an entity or component, in order: [(name, mode, type)]"""
    match = re.search(rf"(entity|component) {unit} is\s+(?:generic \(.*?\);\s+)?"
                      rf"port \((.*?)\n\s*\);", text, re.S)
    ports = []
    for line in match.group(2).split(";"):
        name, rest = line.split(":", 1)
        mode, type_ = rest.split(None, 1)
        ports.append((name.strip(), mode, " ".join(type_.split())))
    return ports


def test_files_and_partitions():
    i = interface()

    assert vhdl.file_names(i) == ["accel_rp_pkg.vhd", "accel_rp_control.vhd",
                                  "accel_rp_rm.vhd", "accel_rp.vhd"]
    assert vhdl.partition_names(i) == {"pkg": "accel.accel_rp_pkg",
                                       "control": "accel.accel_rp_control",
                                       "rm": "accel.accel_rp_rm",
                                       "partition": "accel.accel_rp"}


def test_entity_in_another_library():
    i = interface(entity="cpu.cpu_cfu")

    assert (i.entity_library, i.entity, i.library) == ("cpu", "cpu_cfu", "accel")
    assert vhdl.partition_names(i)["partition"] == "cpu.cpu_cfu"
    assert vhdl.partition_names(i)["rm"] == "accel.cpu_cfu_rm"
    partition = vhdl.files(i, "x.yaml")["cpu_cfu.vhd"]
    # Binds the black box of the library of the modules
    assert "library nsl_amba, nsl_isolation, accel;\nuse accel.all;\n" in partition
    # The components by selected names: the use clause makes the entities
    # of the same names visible
    assert "use accel.cpu_cfu_pkg.all" not in partition
    assert "rm : accel.cpu_cfu_pkg.cpu_cfu_rm\n" in partition


def test_black_box_matches_the_module_side():
    files = vhdl.files(interface(), "x.yaml")

    component = port_clause(files["accel_rp_pkg.vhd"], "accel_rp_rm")
    entity = port_clause(files["accel_rp_rm.vhd"], "accel_rp_rm")

    assert component == entity
    assert [n for n, _, _ in entity] == [
        "clock", "reset_n", "in_tvalid", "in_tready", "in_tdata", "in_tlast",
        "out_tvalid", "out_tdata", "out_tuser", "irq", "mode"]
    assert ("in_tready", "out", "std_logic") in entity
    assert ("out_tdata", "out", "std_logic_vector(15 downto 0)") in entity
    assert ("mode", "in", "std_logic_vector(3 downto 0)") in entity


def test_module_ports():
    files = vhdl.files(interface(), "x.yaml")

    assert port_clause(files["accel_rp_pkg.vhd"], "accel_core") == [
        ("clock_i", "in", "std_ulogic"),
        ("reset_n_i", "in", "std_ulogic"),
        ("in_i", "in", "nsl_amba.axi4_stream.master_t"),
        ("in_o", "out", "nsl_amba.axi4_stream.slave_t"),
        ("out_o", "out", "nsl_amba.axi4_stream.master_t"),
        ("out_i", "in", "nsl_amba.axi4_stream.slave_t"),
        ("irq_o", "out", "std_ulogic"),
        ("mode_i", "in", "std_ulogic_vector(3 downto 0)"),
    ]


def test_clock_and_reset_names():
    files = vhdl.files(interface(clock="clk_i", reset="rstn_i"), "x.yaml")

    for text, unit in ((files["accel_rp_pkg.vhd"], "accel_core"),
                       (files["accel_rp.vhd"], "accel_rp")):
        assert [n for n, _, _ in port_clause(text, unit)][:2] == ["clk_i", "rstn_i"]
    assert "clk_i  => clock," in files["accel_rp_rm.vhd"]


@pytest.mark.parametrize("control, ports", [
    ("bus", ["ctrl_i", "ctrl_o", "decoupled_o"]),
    ("signal", ["decouple_i", "decoupled_o"]),
    ("none", []),
])
def test_partition_ports(control, ports):
    partition = vhdl.files(interface(control=control), "x.yaml")["accel_rp.vhd"]

    names = [n for n, _, _ in port_clause(partition, "accel_rp")]
    assert names == ["clock_i", "reset_n_i", *ports, "in_i", "in_o", "out_o", "out_i",
                     "irq_o", "mode_i"]


def test_control_platform_id_is_optional():
    control = vhdl.files(interface(control="signal"), "x.yaml")["accel_rp_control.vhd"]

    assert "platform_id_c   : boolean := true;" in control
    assert "with_id : if platform_id_c generate" in control
    assert "without_id : if not platform_id_c generate" in control
    bus = vhdl.files(interface(), "x.yaml")["accel_rp.vhd"]
    assert "platform_id_c   => platform_id_c," in bus


def test_control_uses_nsl_rather_than_copies():
    control = vhdl.files(interface(), "x.yaml")["accel_rp_control.vhd"]

    for unit in ("nsl_amba.axi4_mm.axi4_mm_lite_regmap",
                 "nsl_xilinx.usr_access.usr_access_reader"):
        assert f": {unit}\n" in control
    assert "when 0 => r_value_s(0) <= decoupled_i;" in control
    assert "decouple_o <= r.decouple;" in control


def test_bus_partition_has_control_and_gates():
    """The decoupler logic is that of the NSL the project loads"""
    partition = vhdl.files(interface(), "x.yaml")["accel_rp.vhd"]

    assert "control : accel.accel_rp_pkg.accel_rp_control\n" in partition
    for unit in ("nsl_isolation.decoupler.decoupler_sequencer",
                 "nsl_isolation.decoupler.axi4_stream_decoupler",
                 "nsl_amba.packer.axi4_stream_master_packer",
                 "nsl_amba.packer.axi4_stream_slave_packer"):
        assert f": {unit}\n" in partition
    assert partition.count("axi4_stream_decoupler") == 2
    assert "rm : accel.accel_rp_pkg.accel_rp_rm\n" in partition
    assert re.search(r"reset_n\s+=> rm_reset_n_s", partition)


def test_stream_gates_close_at_packet_boundaries():
    """Gates of inputs close first, then those of outputs, with their policy"""
    partition = vhdl.files(interface(), "x.yaml")["accel_rp.vhd"]

    assert re.search(r"in_gate : .*policy_c    => nsl_isolation\.decoupler\.STREAM_HOLD,\s+"
                     r"to_region_c => true\).*"
                     r"decouple_i\s+=> decouple_in_s,\s+closed_o\s+=> closed_in_s\(0\)",
                     partition, re.S)
    assert re.search(r"out_gate : .*policy_c    => nsl_isolation\.decoupler\.STREAM_DROP,\s+"
                     r"to_region_c => false\).*"
                     r"upstream_reset_n_i => rm_reset_n_s,\s+decouple_i\s+=> decouple_out_s,"
                     r"\s+closed_o\s+=> closed_out_s\(0\)", partition, re.S)
    assert "signal closed_in_s     : std_ulogic_vector(0 to 0);" in partition
    assert "signal closed_out_s    : std_ulogic_vector(0 to 0);" in partition
    assert re.search(r"in_count_c\s+=> 1,\s+out_count_c\s+=> 1,\s+ack_count_c\s+=> 0\)",
                     partition)
    assert re.search(r"shutdown_o\s+=> open,", partition)
    assert re.search(r"decouple_in_o\s+=> decouple_in_s,\s+closed_in_i\s+=> closed_in_s,"
                     r"\s+decouple_out_o\s+=> decouple_out_s,\s+closed_out_i\s+=> closed_out_s\)",
                     partition)
    assert "timeout_cycles_c" not in partition
    assert "ack_i" not in partition
    assert "shutdown" not in vhdl.files(interface(), "x.yaml")["accel_rp_rm.vhd"]


def test_shutdown_handshake():
    """The module gets shutdown_i and shutdown_ack_o, the sequencer its ack"""
    files = vhdl.files(interface(shutdown=True), "x.yaml")

    module = port_clause(files["accel_rp_pkg.vhd"], "accel_core")
    assert module[:4] == [("clock_i", "in", "std_ulogic"),
                          ("reset_n_i", "in", "std_ulogic"),
                          ("shutdown_i", "in", "std_ulogic"),
                          ("shutdown_ack_o", "out", "std_ulogic")]
    black_box = port_clause(files["accel_rp_rm.vhd"], "accel_rp_rm")
    assert black_box == port_clause(files["accel_rp_pkg.vhd"], "accel_rp_rm")
    assert black_box[2:4] == [("shutdown", "in", "std_logic"),
                              ("shutdown_ack", "out", "std_logic")]
    assert re.search(r"shutdown_i\s+=> shutdown,\s+shutdown_ack_o\s+=> shutdown_ack,",
                     files["accel_rp_rm.vhd"])

    partition = files["accel_rp.vhd"]
    assert re.search(r"ack_count_c\s+=> 1\)", partition)
    assert re.search(r"shutdown_o\s+=> shutdown_s,\s+ack_i\(0\)\s+=> shutdown_ack_s,",
                     partition)
    assert re.search(r"rm : .*shutdown\s+=> shutdown_s,\s+shutdown_ack\s+=> shutdown_ack_s,",
                     partition, re.S)
    # Not on the entity the static design instantiates
    assert "shutdown" not in str(port_clause(partition, "accel_rp"))


def test_partition_without_streams():
    partition = vhdl.files(interface(ports={"irq": "out"}), "x.yaml")["accel_rp.vhd"]

    assert "closed_in_s" not in partition and "closed_out_s" not in partition
    assert re.search(r"in_count_c\s+=> 0,\s+out_count_c\s+=> 0,", partition)


def test_bus_partition_streams_go_through_the_decoupler():
    partition = vhdl.files(interface(), "x.yaml")["accel_rp.vhd"]

    # Static side ports reach the gates only, the black box the packers
    assert re.search(r"in_gate .*in_i\s+=> in_i,.*out_o\s+=> in_rm_s\.m", partition, re.S)
    assert re.search(r"out_gate .*in_i\s+=> out_rm_s\.m,.*out_o\s+=> out_o,", partition, re.S)
    assert "in_tready  => in_tready_s" in partition
    assert "out_tready" not in partition  # no ready on that stream
    assert re.search(r"irq_gate : nsl_isolation\.decoupler\.signal_decoupler\n"
                     r"\s+generic map \(rest_c => \"0\"\)\n"
                     r".*decouple_i\s+=> decoupled_s,"
                     r".*value_i\(0\)\s+=> irq_s,"
                     r".*value_o\(0\)\s+=> irq_o\)", partition, re.S)


def test_plain_vector_outputs_go_through_the_signal_decoupler():
    vector = "library: accel\nentity: accel_rp\nports: {status: out 4, mode: in 2}\n"
    partition = vhdl.files(interface(vector), "x.yaml")["accel_rp.vhd"]

    assert re.search(r"status_gate : nsl_isolation\.decoupler\.signal_decoupler\n"
                     r"\s+generic map \(rest_c => \(3 downto 0 => '0'\)\)\n"
                     r".*value_i\s+=> std_ulogic_vector\(status_s\),"
                     r".*value_o\s+=> status_o\)", partition, re.S)
    assert "mode_gate" not in partition  # inputs: the module is in reset
    none = vhdl.files(interface(vector, control="none"), "x.yaml")
    assert "signal_decoupler" not in none["accel_rp.vhd"]


def test_rest_values():
    ports = ("library: accel\nentity: accel_rp\nports:\n"
             "  irq_n: {direction: out, rest: 1}\n"
             "  status: {direction: out, width: 8, rest: \"10100101\"}\n"
             "  count: {direction: out, width: 4, rest: 0xA}\n"
             "  done: {direction: out}\n")
    i = interface(ports)
    assert [(p.kind, p.width, p.rest) for p in i.ports] == [
        ("std_ulogic", 0, "1"), ("std_ulogic_vector", 8, "10100101"),
        ("std_ulogic_vector", 4, "1010"), ("std_ulogic", 0, None)]

    partition = vhdl.files(i, "x.yaml")["accel_rp.vhd"]
    for name, rest in [("irq_n", '"1"'), ("status", '"10100101"'), ("count", '"1010"'),
                       ("done", '"0"')]:
        assert re.search(rf"{name}_gate : nsl_isolation\.decoupler\.signal_decoupler\n"
                         rf"\s+generic map \(rest_c => {re.escape(rest)}\)", partition), name


def test_signal_partition_is_driven_by_its_port():
    partition = vhdl.files(interface(control="signal"), "x.yaml")["accel_rp.vhd"]

    assert "decouple_s <= decouple_i;" in partition
    assert "_control" not in partition
    assert partition.count("axi4_stream_decoupler") == 2


def test_none_partition_has_no_isolation():
    partition = vhdl.files(interface(control="none"), "x.yaml")["accel_rp.vhd"]

    for word in ("decoupler", "_control", "decoupled_s"):
        assert word not in partition
    assert re.search(r"reset_n\s+=> reset_n_i,", partition)
    assert "irq_o <= irq_s;" in partition


def test_dependencies():
    i = interface()
    names = vhdl.partition_names(i)

    assert names["control"] in vhdl.dependencies(i, "partition")
    assert names["rm"] not in vhdl.dependencies(i, "partition")  # the black box
    assert names["control"] not in vhdl.dependencies(interface(control="none"), "partition")


def test_module_wrapper_instantiates_the_module_component():
    wrapper = vhdl.files(interface(), "x.yaml")["accel_rp_rm.vhd"]

    assert "module : accel_core\n" in wrapper
    assert "mode_s <= std_ulogic_vector(mode);" in wrapper


def test_generated_header():
    for content in vhdl.files(interface(), "a/b.yaml").values():
        assert content.startswith("-- Generated by the NSL gbs plugin from a/b.yaml.")


# --- Repository ----------------------------------------------------------------------------

def description(tmp_path, name="accel.dfx.yaml", text=INTERFACE):
    path = tmp_path / name
    path.write_text("region: [SLICE_X0Y0:SLICE_X1Y1]\ninterface:\n"
                    + "".join(f"  {line}\n" for line in text.strip().splitlines()))
    return path


def test_load_description(tmp_path):
    path = description(tmp_path)

    repository = DfxPartitionLoader(path).load()

    assert repository.file_types() == {DESCRIPTION_TYPE}
    assert repository.partition_lookup("accel.accel_rp_other", {}) is None
    assert repository.partition_lookup("other.accel_rp", {}) is None
    partition = repository.partition_lookup("accel.accel_rp", {})
    assert [(s.path, s.file_type) for s in partition.sources] == [(path, DESCRIPTION_TYPE)]
    assert partition.deps == vhdl.dependencies(interface(), "partition")
    assert repository.partition_lookup("accel.accel_rp_pkg", {}).deps == \
        vhdl.DEPENDENCIES["pkg"]


def test_load_entity_of_another_library(tmp_path):
    path = description(tmp_path, text=INTERFACE.replace("entity: accel_rp", "entity: cpu.cfu"))

    repository = DfxPartitionLoader(path).load()

    assert repository.partition_lookup("cpu.cfu", {}) is not None
    assert repository.partition_lookup("accel.cfu_rm", {}) is not None
    assert repository.partition_lookup("accel.cfu", {}) is None


def test_load_package(tmp_path):
    other = INTERFACE.replace("library: accel", "library: other")
    package = tmp_path / "platform.zip"
    with zipfile.ZipFile(package, "w") as zf:
        zf.writestr("manifest.json", "{}")
        zf.write(description(tmp_path), "accelerator/description.yaml")
        zf.write(description(tmp_path, "o.yaml", other), "other/description.yaml")

    repository = DfxPartitionLoader(package).load()

    assert repository.file_types() == {PLATFORM_TYPE}
    module = repository.partition_lookup("other.accel_rp", {})
    assert [(s.path, s.file_type) for s in module.sources] == [(package, PLATFORM_TYPE)]


@pytest.mark.parametrize("content, message", [
    (None, "no such partition description"),
    ("region: []\n", "no 'interface'"),
    ("interface: [\n", "invalid YAML"),
    ("interface: {library: a}\n", "interface: missing 'entity'"),
])
def test_load_errors(tmp_path, content, message):
    path = tmp_path / "d.yaml"
    if content is not None:
        path.write_text(content)

    with pytest.raises(LoadError, match=message):
        DfxPartitionLoader(path).load()


def test_load_package_without_description(tmp_path):
    package = tmp_path / "platform.zip"
    with zipfile.ZipFile(package, "w") as zf:
        zf.writestr("manifest.json", "{}")

    with pytest.raises(LoadError, match="describes no partition interface"):
        DfxPartitionLoader(package).load()


def test_name_prefixes_the_other_units():
    i = interface(entity="cpu.cpu_cfu", name="text")

    assert vhdl.partition_names(i) == {"pkg": "accel.text_pkg", "control": "accel.text_control",
                                       "rm": "accel.text_rm", "partition": "cpu.cpu_cfu"}
    files = vhdl.files(i, "x.yaml")
    assert "entity text_rm is" in files["text_rm.vhd"]
    assert "rm : accel.text_pkg.text_rm\n" in files["cpu_cfu.vhd"]
    assert interface(name="text").module == "accel_core"
    assert interface(name="text", module=None).module == "text_module"
