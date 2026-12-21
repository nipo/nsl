"""Units generated around DFX reconfigurable partitions"""

import re
import zipfile

import pytest
import yaml

from gbs.plugin.nsl.dfx import vhdl
from gbs.plugin.nsl.dfx.description import Interface, InterfaceError, Stream
from gbs.plugin.nsl.dfx.repository import (DESCRIPTION_TYPE, PLATFORM_TYPE,
                                           DfxPartitionLoader)
from gbs.repository.loader import LoadError

INTERFACE = """
library: accel
entity: accel_rp
module: accel_core
ports:
  in:   {type: axi4-stream, direction: in, bytes: 3, last: true}
  out:  {type: axi4-stream, direction: out, bytes: 2, ready: false, user: 2}
  irq:  {type: std_ulogic, direction: out}
  mode: {type: std_ulogic_vector, direction: in, width: 4}
"""


def interface(text=INTERFACE, **changes):
    data = yaml.safe_load(text)
    data.update(changes)
    return Interface.parse({k: v for k, v in data.items() if v is not None})


# --- Description -------------------------------------------------------------------

def test_parse():
    i = interface()

    assert (i.library, i.entity, i.module) == ("accel", "accel_rp", "accel_core")
    assert [p.name for p in i.ports] == ["in", "out", "irq", "mode"]
    assert i.ports[1].stream == Stream(bytes=2, ready=False, user=2)
    assert i.ports[3].width == 4


def test_module_defaults_to_entity_name():
    assert interface(module=None).module == "accel_rp_module"


@pytest.mark.parametrize("changes, message", [
    (dict(library=None), "missing 'library'"),
    (dict(entity="Accel"), "no valid name"),
    (dict(module="accel_rp"), "different names"),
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
])
def test_parse_errors(changes, message):
    with pytest.raises(InterfaceError, match=message):
        interface(**changes)


def test_stream_config_and_fields():
    stream = Stream(bytes=2, ready=False, user=2, keep=True)

    assert stream.config() == ("nsl_amba.axi4_stream.config(bytes => 2, user => 2, "
                               "keep => true, ready => false)")
    assert [f for f, _, _ in stream.fields()] == ["tvalid", "tdata", "tkeep", "tuser"]


# --- VHDL --------------------------------------------------------------------------------

def port_clause(text, unit):
    """Ports of an entity or component, in order: [(name, mode, type)]"""
    match = re.search(rf"(entity|component) {unit} is\s+port \((.*?)\n\s*\);", text, re.S)
    ports = []
    for line in match.group(2).split(";"):
        name, rest = line.split(":", 1)
        mode, type_ = rest.split(None, 1)
        ports.append((name.strip(), mode, " ".join(type_.split())))
    return ports


def test_files_and_partitions():
    i = interface()

    assert vhdl.file_names(i) == ["accel_rp_pkg.vhd", "accel_rp_shell.vhd", "accel_rp.vhd"]
    assert vhdl.partition_names(i) == {"pkg": "accel.accel_rp_pkg",
                                       "shell": "accel.accel_rp_shell",
                                       "module": "accel.accel_rp"}


def test_black_box_matches_the_module_side():
    files = vhdl.files(interface(), "x.yaml")

    component = port_clause(files["accel_rp_pkg.vhd"], "accel_rp")
    entity = port_clause(files["accel_rp.vhd"], "accel_rp")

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


def test_shell_uses_nsl_rather_than_copies():
    """The decoupler logic is that of the NSL the project loads"""
    shell = vhdl.files(interface(), "x.yaml")["accel_rp_shell.vhd"]

    for unit in ("nsl_amba.decoupler.decoupler_sequencer",
                 "nsl_amba.decoupler.axi4_stream_decoupler",
                 "nsl_amba.packer.axi4_stream_master_packer",
                 "nsl_amba.packer.axi4_stream_slave_packer",
                 "nsl_amba.axi4_mm.axi4_mm_lite_regmap",
                 "nsl_xilinx.usr_access.usr_access_reader"):
        assert f": {unit}\n" in shell
    assert shell.count("axi4_stream_decoupler") == 2
    assert "rp : accel_rp\n" in shell


def test_shell_streams_go_through_the_decoupler():
    shell = vhdl.files(interface(), "x.yaml")["accel_rp_shell.vhd"]

    # Static side ports reach the gates only, the black box the packers
    assert re.search(r"in_gate .*in_i\s+=> in_i,.*out_o\s+=> in_rp_s\.m", shell, re.S)
    assert re.search(r"out_gate .*in_i\s+=> out_rp_s\.m,.*out_o\s+=> out_o,", shell, re.S)
    assert "in_tready  => in_tready_s" in shell
    assert "out_tready" not in shell  # no ready on that stream
    assert "irq_o <= irq_s when decoupled_s = '0' else '0';" in shell


def test_module_wrapper_instantiates_the_module_component():
    wrapper = vhdl.files(interface(), "x.yaml")["accel_rp.vhd"]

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
    shell = repository.partition_lookup("accel.accel_rp_shell", {})
    assert [(s.path, s.file_type) for s in shell.sources] == [(path, DESCRIPTION_TYPE)]
    assert shell.deps == vhdl.DEPENDENCIES["shell"] | {"accel.accel_rp_pkg"}
    assert repository.partition_lookup("accel.accel_rp_pkg", {}).deps == \
        vhdl.DEPENDENCIES["pkg"]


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
