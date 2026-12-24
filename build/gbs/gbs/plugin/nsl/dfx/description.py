"""Interface of a reconfigurable partition, as its description file has it

The description file of a DFX partition (the ``file`` of a partition of
a gbs platform) has its region, which gbs reads, and its interface,
read here::

    region: [SLICE_X38Y60:SLICE_X47Y119]
    interface:
      library: accel                # library of the generated units and of the modules (default work)
      entity: accelerator           # what the static design instantiates
      name: accelerator             # prefix of the other generated units (default: entity)
      module: accel_core            # entity every module implements (default <name>_module)
      control: bus                  # bus (default), signal or none
      shutdown: false               # module acknowledges shutdown (default false)
      ports:
        in:   {axi4-stream: in, bytes: 3, last: true, decoupled: hold}
        out:  {axi4-stream: out, bytes: 3, last: true, decoupled: drop}
        irq:  out                   # std_ulogic
        mode: in 4                  # std_ulogic_vector(3 downto 0)
        irq_n:  {direction: out, rest: 1}
        status: {direction: out, width: 8, rest: "10100101"}
        regs: {axi4-mm: slave, address_width: 12, data_bus_width: 32}
        dma:  {axi4-mm: master, address_width: 32, data_bus_width: 64, id_width: 1, max_length: 16, burst: true}

Directions are seen from the module. The map form of a port gives its
direction, its width for a std_ulogic_vector (``type`` may be given,
``{type: std_ulogic_vector, direction: in, width: 4}``) and, for an
output, its ``rest``: the value it reads while the module is decoupled,
0 by default. ``rest`` is a string of bits, most significant first, as
wide as the port, or a natural number. Inputs are not gated (the module
is in reset), and with ``control: none`` nothing is: no ``rest`` there.

On decoupling, stream gates close at the next packet boundary (after a
beat with last, or at once between packets): gates of inputs first,
gates of outputs once all inputs are closed. Nothing is ever cut, and
there is no timeout: software waits for decoupled as long as it likes,
then withdraws the request to give up. Every stream port says what its
closed gate does with what comes from upstream, ``decoupled: hold``
(upstream waits) or ``decoupled: drop`` (whole packets discarded), with
no default.

AXI4-MM ports, ``{axi4-mm: slave|master, address_width: 15,
data_bus_width: 32}``, give the role of the module (slave: the static
design addresses the module; master: the module addresses the static
design). Other keys, as nsl_amba.axi4_mm.config: ``user_width``,
``id_width``, ``max_length`` (1 for AXI4-Lite, the default), and the
booleans ``size``, ``region``, ``qos``, ``cache``, ``burst``, ``lock``.
Their gates close between transactions, once every one in flight is
answered: requests already shown are always taken. A closed slave gate
answers new requests itself (SLVERR, read data 0), a closed master gate
holds the module's requests (its ready low): no policy key.

With ``shutdown: true``, the module gets ``shutdown_i`` and
``shutdown_ack_o``. Once shutdown_i is high, it starts no new packet,
completes the started ones, then holds shutdown_ack_o high. The gates
close after the acknowledge, so nothing is lost. shutdown_i may fall
again before (cancel): the module goes on. Both keys need a decoupler:
not with ``control: none``.

Library work, the default, is that of the root partitions of a project:
modules may then be sources of the project rather than of a library.

The generated units go in the library of the modules: the module
wrapper instantiates the module through a component, which binds to the
entity of the same name in its library. Only the entity the static
design instantiates may be put in another library, as ``lib.name``: a
replacement of a unit some IP binds by component, such as the NeoRV32
CFU. It sees the units of the library of the modules through a use
clause, that library is then analysed first.

``clock`` and ``reset`` name the clock and the (active low) reset ports
of that entity and of the modules, ``clock_i`` and ``reset_n_i`` by
default.
"""

from __future__ import annotations
import re
from dataclasses import dataclass, field
from typing import Any, Optional

__all__ = ["Interface", "InterfaceError", "Mm", "Port", "Stream"]

_NAME = re.compile(r"[a-z][a-z0-9]*(_[a-z0-9]+)*")
_RESERVED = {"clock", "reset_n", "ctrl", "decouple", "decoupled", "rm",
             "shutdown", "shutdown_ack"}
_QUALIFIED = re.compile(r"(?:([a-z][a-z0-9]*(?:_[a-z0-9]+)*)\.)?([a-z][a-z0-9]*(?:_[a-z0-9]+)*)")

CONTROLS = ("bus", "signal", "none")


class InterfaceError(ValueError):
    """Invalid interface description"""


def _name(where: str, value: Any, pattern=_NAME) -> str:
    if not isinstance(value, str) or not pattern.fullmatch(value):
        raise InterfaceError(f"{where}: {value!r} is no valid name: lower case letters, "
                             f"digits and single underscores, starting with a letter")
    return value


def _natural(where: str, data: dict, key: str, default: int, top: int) -> int:
    value = data.get(key, default)
    if not isinstance(value, int) or isinstance(value, bool) or not 0 <= value <= top:
        raise InterfaceError(f"{where}: '{key}' must be an integer from 0 to {top}")
    return value


def _flag(where: str, data: dict, key: str, default: bool) -> bool:
    value = data.get(key, default)
    if not isinstance(value, bool):
        raise InterfaceError(f"{where}: '{key}' must be true or false")
    return value


@dataclass(frozen=True)
class Stream:
    """AXI4-Stream options, those of nsl_amba.axi4_stream.config()"""
    bytes: int
    last: bool = False
    keep: bool = False
    strobe: bool = False
    ready: bool = True
    user: int = 0
    id: int = 0
    dest: int = 0
    # What the closed gate does with upstream: hold or drop. Required with
    # a decoupler, see Interface.
    decoupled: Optional[str] = None

    @classmethod
    def parse(cls, where: str, data: dict) -> "Stream":
        if "bytes" not in data:
            raise InterfaceError(f"{where}: missing 'bytes'")
        stream = cls(
            bytes=_natural(where, data, "bytes", 0, 64),
            last=_flag(where, data, "last", False),
            keep=_flag(where, data, "keep", False),
            strobe=_flag(where, data, "strobe", False),
            ready=_flag(where, data, "ready", True),
            user=_natural(where, data, "user", 0, 32),
            id=_natural(where, data, "id", 0, 24),
            dest=_natural(where, data, "dest", 0, 24),
            decoupled=data.get("decoupled"),
        )
        if stream.decoupled not in (None, "hold", "drop"):
            raise InterfaceError(f"{where}: 'decoupled' must be hold or drop")
        if stream.id + stream.dest > 24:
            raise InterfaceError(f"{where}: id + dest may not exceed 24 bits")
        return stream

    def config(self) -> str:
        """VHDL expression of the configuration"""
        args = [f"bytes => {self.bytes}"]
        for key in ("user", "id", "dest"):
            if getattr(self, key):
                args.append(f"{key} => {getattr(self, key)}")
        for key, default in (("keep", False), ("strobe", False), ("ready", True),
                             ("last", False)):
            if getattr(self, key) != default:
                args.append(f"{key} => {str(getattr(self, key)).lower()}")
        return f"nsl_amba.axi4_stream.config({', '.join(args)})"

    def fields(self) -> list[tuple[str, str, Optional[int]]]:
        """Flat signals: (name, direction from the master, width or None)

        Width is in bits, None for a scalar.
        """
        fields = [("tvalid", "out", None)]
        if self.ready:
            fields.append(("tready", "in", None))
        if self.bytes:
            fields.append(("tdata", "out", 8 * self.bytes))
        if self.strobe:
            fields.append(("tstrb", "out", self.bytes))
        if self.keep:
            fields.append(("tkeep", "out", self.bytes))
        if self.last:
            fields.append(("tlast", "out", None))
        for key in ("id", "dest", "user"):
            if getattr(self, key):
                fields.append((f"t{key}", "out", getattr(self, key)))
        return fields


@dataclass(frozen=True)
class Mm:
    """AXI4-MM options, those of nsl_amba.axi4_mm.config()"""
    address_width: int
    data_bus_width: int
    user_width: int = 0
    id_width: int = 0
    max_length: int = 1
    size: bool = False
    region: bool = False
    qos: bool = False
    cache: bool = False
    burst: bool = False
    lock: bool = False

    @classmethod
    def parse(cls, where: str, data: dict) -> "Mm":
        for key in ("address_width", "data_bus_width"):
            if key not in data:
                raise InterfaceError(f"{where}: missing '{key}'")
        mm = cls(
            address_width=_natural(where, data, "address_width", 0, 64),
            data_bus_width=_natural(where, data, "data_bus_width", 0, 1024),
            user_width=_natural(where, data, "user_width", 0, 64),
            id_width=_natural(where, data, "id_width", 0, 32),
            max_length=_natural(where, data, "max_length", 1, 256),
            size=_flag(where, data, "size", False),
            region=_flag(where, data, "region", False),
            qos=_flag(where, data, "qos", False),
            cache=_flag(where, data, "cache", False),
            burst=_flag(where, data, "burst", False),
            lock=_flag(where, data, "lock", False),
        )
        if not mm.address_width:
            raise InterfaceError(f"{where}: 'address_width' must be positive")
        bus = mm.data_bus_width
        if bus < 8 or bus % 8 or (bus // 8) & (bus // 8 - 1):
            raise InterfaceError(f"{where}: 'data_bus_width' must be 8 bits times a "
                                 f"power of two")
        if not mm.max_length or mm.max_length & (mm.max_length - 1):
            raise InterfaceError(f"{where}: 'max_length' must be a power of two")
        return mm

    @property
    def len_width(self) -> int:
        return (self.max_length - 1).bit_length()

    def config(self) -> str:
        """VHDL expression of the configuration"""
        args = [f"address_width => {self.address_width}",
                f"data_bus_width => {self.data_bus_width}"]
        for key in ("user_width", "id_width"):
            if getattr(self, key):
                args.append(f"{key} => {getattr(self, key)}")
        if self.max_length != 1:
            args.append(f"max_length => {self.max_length}")
        for key in ("size", "region", "qos", "cache", "burst", "lock"):
            if getattr(self, key):
                args.append(f"{key} => true")
        return f"nsl_amba.axi4_mm.config({', '.join(args)})"

    def fields(self) -> list[tuple[str, str, Optional[int]]]:
        """Flat signals, as the NSL MM packers name them: (name, direction
        from the master, width or None)

        Only those the configuration has. Width is in bits, None for a
        scalar.
        """
        burst = self.burst and self.len_width != 0
        fields: list[tuple[str, str, Optional[int]]] = []
        for ch in ("aw", "ar"):
            if self.id_width:
                fields.append((f"{ch}id", "out", self.id_width))
            fields.append((f"{ch}addr", "out", self.address_width))
            if self.len_width:
                fields.append((f"{ch}len", "out", self.len_width))
            for key, name, width in (("size", "size", 3), ("burst", "burst", 2),
                                     ("lock", "lock", 1), ("cache", "cache", 4)):
                if (burst if key == "burst" else getattr(self, key)):
                    fields.append((f"{ch}{name}", "out", width))
            fields.append((f"{ch}prot", "out", 3))
            for key, width in (("qos", 4), ("region", 4)):
                if getattr(self, key):
                    fields.append((f"{ch}{key}", "out", width))
            if self.user_width:
                fields.append((f"{ch}user", "out", self.user_width))
            fields += [(f"{ch}valid", "out", None), (f"{ch}ready", "in", None)]
            if ch == "aw":
                fields += [("wdata", "out", self.data_bus_width),
                           ("wstrb", "out", self.data_bus_width // 8)]
                if self.len_width:
                    fields.append(("wlast", "out", None))
                if self.user_width:
                    fields.append(("wuser", "out", self.user_width))
                fields += [("wvalid", "out", None), ("wready", "in", None)]
                if self.id_width:
                    fields.append(("bid", "in", self.id_width))
                fields.append(("bresp", "in", 2))
                if self.user_width:
                    fields.append(("buser", "in", self.user_width))
                fields += [("bvalid", "in", None), ("bready", "out", None)]
        if self.id_width:
            fields.append(("rid", "in", self.id_width))
        fields += [("rdata", "in", self.data_bus_width), ("rresp", "in", 2)]
        if self.len_width:
            fields.append(("rlast", "in", None))
        if self.user_width:
            fields.append(("ruser", "in", self.user_width))
        fields += [("rvalid", "in", None), ("rready", "out", None)]
        return fields


@dataclass(frozen=True)
class Port:
    """A port of the partition

    Attributes:
        name: Port name, prefix of the flat signals
        kind: axi4-stream, axi4-mm, std_ulogic or std_ulogic_vector
        direction: in or out, seen from the module. For axi4-mm, in is a
            slave (requests go in), out a master.
        width: Width of a std_ulogic_vector
        stream: Options of an axi4-stream
        mm: Options of an axi4-mm
        rest: Value of an output while the module is decoupled, as bits
            most significant first, None for all zeros
    """
    name: str
    kind: str
    direction: str
    width: int = 0
    stream: Optional[Stream] = None
    rest: Optional[str] = None
    mm: Optional[Mm] = None

    KINDS = ("axi4-stream", "axi4-mm", "std_ulogic", "std_ulogic_vector")

    @property
    def gated(self) -> bool:
        """Has a gate closing at boundaries (packets, transactions)"""
        return self.stream is not None or self.mm is not None

    _SHORT = re.compile(r"(in|out)(?:\s+([0-9]+))?")

    @classmethod
    def _expand(cls, where: str, data: Any) -> Any:
        """Long form of the short ones: `in`, `out 32`, `{axi4-stream: in, ...}`"""
        if isinstance(data, str):
            match = cls._SHORT.fullmatch(data.strip())
            if match is None:
                raise InterfaceError(f"{where}: expected 'in', 'out', or a direction "
                                     f"and a width, such as 'in 32'")
            if match.group(2) is None:
                return {"type": "std_ulogic", "direction": match.group(1)}
            return {"type": "std_ulogic_vector", "direction": match.group(1),
                    "width": int(match.group(2))}
        if isinstance(data, dict) and "axi4-stream" in data:
            if "type" in data or "direction" in data:
                raise InterfaceError(f"{where}: 'axi4-stream' gives the direction, "
                                     f"without 'type' nor 'direction'")
            data = dict(data)
            return {"type": "axi4-stream", "direction": data.pop("axi4-stream"), **data}
        if isinstance(data, dict) and "axi4-mm" in data:
            if "type" in data or "direction" in data:
                raise InterfaceError(f"{where}: 'axi4-mm' gives the role, "
                                     f"without 'type' nor 'direction'")
            data = dict(data)
            role = data.pop("axi4-mm")
            if role not in ("slave", "master"):
                raise InterfaceError(f"{where}: 'axi4-mm' must be slave or master, "
                                     f"the role of the module")
            return {"type": "axi4-mm", "direction": "in" if role == "slave" else "out",
                    **data}
        if isinstance(data, dict) and "type" not in data:
            return {"type": "std_ulogic_vector" if "width" in data else "std_ulogic", **data}
        return data

    @staticmethod
    def _rest(where: str, value: Any, width: int) -> str:
        """Bits of a rest value, most significant first"""
        if isinstance(value, bool):
            value = int(value)
        if isinstance(value, int):
            if not 0 <= value < 2 ** width:
                raise InterfaceError(f"{where}: 'rest' {value} does not fit in {width} bits")
            return format(value, f"0{width}b")
        if isinstance(value, str) and re.fullmatch(r"[01]+", value):
            if len(value) != width:
                raise InterfaceError(f"{where}: 'rest' {value!r} has {len(value)} bits, "
                                     f"the port {width}")
            return value
        raise InterfaceError(f"{where}: 'rest' must be a string of bits, such as "
                             f"{'1' * width!r}, or a natural number")

    @classmethod
    def parse(cls, name: Any, data: Any) -> "Port":
        where = f"port {name!r}"
        _name(where, name)
        if name in _RESERVED:
            raise InterfaceError(f"{where}: name reserved for the generated units")
        data = cls._expand(where, data)
        if not isinstance(data, dict):
            raise InterfaceError(f"{where}: must be a mapping, or a direction")
        kind = data.get("type")
        if kind not in cls.KINDS:
            raise InterfaceError(f"{where}: 'type' must be one of {', '.join(cls.KINDS)}")
        direction = data.get("direction")
        if direction not in ("in", "out"):
            raise InterfaceError(f"{where}: 'direction' must be in or out, "
                                 f"seen from the module")
        known = {"type", "direction"} | {
            "axi4-stream": set(Stream.__dataclass_fields__),
            "axi4-mm": set(Mm.__dataclass_fields__),
            "std_ulogic": {"rest"},
            "std_ulogic_vector": {"width", "rest"},
        }[kind]
        unknown = set(data) - known
        if unknown:
            raise InterfaceError(f"{where}: unknown keys for {kind}: "
                                 f"{', '.join(sorted(map(str, unknown)))}")
        if kind == "axi4-stream":
            return cls(name, kind, direction, stream=Stream.parse(where, data))
        if kind == "axi4-mm":
            return cls(name, kind, direction, mm=Mm.parse(where, data))
        width = 0
        if kind == "std_ulogic_vector":
            if "width" not in data:
                raise InterfaceError(f"{where}: missing 'width'")
            width = _natural(where, data, "width", 0, 4096)
            if not width:
                raise InterfaceError(f"{where}: 'width' must be positive")
        rest = None
        if "rest" in data:
            if direction != "out":
                raise InterfaceError(f"{where}: 'rest' is for outputs, inputs are not gated")
            rest = cls._rest(where, data["rest"], width or 1)
        return cls(name, kind, direction, width=width, rest=rest)


@dataclass(frozen=True)
class Interface:
    """Interface of a reconfigurable partition

    Attributes:
        library: Library of the generated units and of the modules
        entity: Entity the static design instantiates
        module: Entity every module implements, with record ports
        ports: Ports besides the clock and the reset, in order
        name: Prefix of the names of the other generated units, entity
            by default
        entity_library: Library of entity, that of the units by default
        control: Where the decoupler control is: bus, the entity has an
            AXI4-Lite control port; signal, it has decouple_i and
            decoupled_o, the control entity being instantiated apart;
            none, it has no isolation at all
        clock: Clock port of the entity and of the modules
        reset: Active low reset port of the entity and of the modules
        shutdown: Whether the modules have shutdown_i and shutdown_ack_o
    """
    library: str
    entity: str
    module: str
    ports: tuple[Port, ...] = field(default_factory=tuple)
    entity_library: str = ""
    name: str = ""
    control: str = "bus"
    clock: str = "clock_i"
    reset: str = "reset_n_i"
    shutdown: bool = False

    KEYS = {"library", "entity", "name", "module", "ports", "control", "clock", "reset",
            "shutdown"}

    @classmethod
    def parse(cls, data: Any) -> "Interface":
        """Parse the `interface` key of a description file

        Raises:
            InterfaceError: If it is invalid
        """
        if not isinstance(data, dict):
            raise InterfaceError("'interface' must be a mapping")
        unknown = set(data) - cls.KEYS
        if unknown:
            raise InterfaceError(f"unknown keys: {', '.join(sorted(map(str, unknown)))}")
        for key in ("entity", "ports"):
            if key not in data:
                raise InterfaceError(f"missing '{key}'")
        qualified = data["entity"]
        match = _QUALIFIED.fullmatch(qualified) if isinstance(qualified, str) else None
        if match is None:
            _name("entity", qualified)
        if match.group(1) and "library" not in data:
            # Its units see the others by the name of their library: in
            # another library, work would be that one
            raise InterfaceError(f"missing 'library': entity {qualified} is in another "
                                 f"library, the other units and the modules need one "
                                 f"they can name")
        library = _name("library", data.get("library", "work"))
        if match.group(1) and library == "work":
            raise InterfaceError(f"'library' may not be work: entity {qualified} is in "
                                 f"another library, where work names that one")
        entity_library, entity = match.group(1) or library, match.group(2)
        name = _name("name", data.get("name", entity))
        module = _name("module", data.get("module", f"{name}_module"))
        units = {entity, f"{name}_pkg", f"{name}_control", f"{name}_rm"}
        if module in units:
            raise InterfaceError(f"'module' may not be named {module}, the name of "
                                 f"a generated unit")
        control = data.get("control", "bus")
        if control not in CONTROLS:
            raise InterfaceError(f"'control' must be one of {', '.join(CONTROLS)}")
        clock = _name("clock", data.get("clock", "clock_i"))
        reset = _name("reset", data.get("reset", "reset_n_i"))
        ports = data["ports"]
        if not isinstance(ports, dict) or not ports:
            raise InterfaceError("'ports' must be a non-empty mapping")
        shutdown = _flag("interface", data, "shutdown", False)
        interface = cls(library, entity, module,
                        tuple(Port.parse(name, p) for name, p in ports.items()),
                        entity_library, name, control, clock, reset, shutdown)
        if control == "none":
            if "shutdown" in data:
                raise InterfaceError("'shutdown' needs a decoupler, there is none "
                                     "with control none")
            for port in interface.ports:
                if port.rest is not None:
                    raise InterfaceError(f"port {port.name!r}: 'rest' needs a decoupler, "
                                         f"there is none with control none")
                if port.stream is not None and port.stream.decoupled is not None:
                    raise InterfaceError(f"port {port.name!r}: 'decoupled' needs a "
                                         f"decoupler, there is none with control none")
        else:
            for port in interface.streams:
                if port.stream.decoupled is None:
                    raise InterfaceError(f"port {port.name!r}: missing 'decoupled': hold "
                                         f"(the sender waits while decoupled) or drop "
                                         f"(its packets are discarded, whole)")
        names = [n for n, _, _ in interface.entity_ports()]
        clashes = sorted({n for n in names if names.count(n) > 1})
        if clashes:
            raise InterfaceError(f"port names used twice: {', '.join(clashes)}")
        return interface

    def entity_ports(self) -> list[tuple[str, str, str]]:
        """Ports of the entity the static design instantiates: (name,
        mode, type)"""
        ports = [(self.clock, "in", "std_ulogic"), (self.reset, "in", "std_ulogic")]
        if self.control == "bus":
            ports += [("ctrl_i", "in", "nsl_amba.axi4_mm.master_t"),
                      ("ctrl_o", "out", "nsl_amba.axi4_mm.slave_t"),
                      ("decoupled_o", "out", "std_ulogic")]
        elif self.control == "signal":
            ports += [("decouple_i", "in", "std_ulogic"),
                      ("decoupled_o", "out", "std_ulogic")]
        return ports + self.record_ports()

    def record_ports(self) -> list[tuple[str, str, str]]:
        """Ports of the module entity, clock and reset aside: (name,
        mode, type)"""
        ports = []
        for port in self.ports:
            if port.gated:
                pkg = "axi4_stream" if port.stream is not None else "axi4_mm"
                if port.direction == "in":
                    ports += [(f"{port.name}_i", "in", f"nsl_amba.{pkg}.master_t"),
                              (f"{port.name}_o", "out", f"nsl_amba.{pkg}.slave_t")]
                else:
                    ports += [(f"{port.name}_o", "out", f"nsl_amba.{pkg}.master_t"),
                              (f"{port.name}_i", "in", f"nsl_amba.{pkg}.slave_t")]
            else:
                suffix = "_i" if port.direction == "in" else "_o"
                type_ = ("std_ulogic" if port.kind == "std_ulogic"
                         else f"std_ulogic_vector({port.width - 1} downto 0)")
                ports.append((f"{port.name}{suffix}", port.direction, type_))
        return ports

    def module_ports(self) -> list[tuple[str, str, str]]:
        ports = [(self.clock, "in", "std_ulogic"), (self.reset, "in", "std_ulogic")]
        if self.shutdown:
            ports += [("shutdown_i", "in", "std_ulogic"),
                      ("shutdown_ack_o", "out", "std_ulogic")]
        return ports + self.record_ports()

    @property
    def streams(self) -> list[Port]:
        return [p for p in self.ports if p.stream is not None]

    @property
    def gated(self) -> list[Port]:
        """Ports with a gate: streams and AXI4-MM ports"""
        return [p for p in self.ports if p.gated]
