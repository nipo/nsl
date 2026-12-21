"""Interface of a reconfigurable partition, as its description file has it

The description file of a DFX partition (the ``file`` of a partition of
a gbs platform) has its region, which gbs reads, and its interface,
read here::

    region: [SLICE_X38Y60:SLICE_X47Y119]
    interface:
      library: accel                # library of the generated units
      entity: accel_rp              # black box entity, flat ports
      module: accel_core            # entity every module implements
      ports:
        in:   {type: axi4-stream, direction: in, bytes: 3, last: true}
        out:  {type: axi4-stream, direction: out, bytes: 3, last: true}
        irq:  {type: std_ulogic, direction: out}
        mode: {type: std_ulogic_vector, direction: in, width: 4}

Directions are seen from the module.

The generated units go in the library of the modules: the module
wrapper instantiates the module through a component, which every tool
binds to the entity of the same name in the library of the wrapper.
Vivado also finds it in another library, GHDL does not.
"""

from __future__ import annotations
import re
from dataclasses import dataclass, field
from typing import Any, Optional

__all__ = ["Interface", "InterfaceError", "Port", "Stream"]

_NAME = re.compile(r"[a-z][a-z0-9]*(_[a-z0-9]+)*")
_RESERVED = {"clock", "reset_n", "ctrl", "decoupled", "rp"}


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
        )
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
class Port:
    """A port of the partition

    Attributes:
        name: Port name, prefix of the flat signals
        kind: axi4-stream, std_ulogic or std_ulogic_vector
        direction: in or out, seen from the module
        width: Width of a std_ulogic_vector
        stream: Options of an axi4-stream
    """
    name: str
    kind: str
    direction: str
    width: int = 0
    stream: Optional[Stream] = None

    KINDS = ("axi4-stream", "std_ulogic", "std_ulogic_vector")

    @classmethod
    def parse(cls, name: Any, data: Any) -> "Port":
        where = f"port {name!r}"
        _name(where, name)
        if name in _RESERVED:
            raise InterfaceError(f"{where}: name reserved for the generated units")
        if not isinstance(data, dict):
            raise InterfaceError(f"{where}: must be a mapping")
        kind = data.get("type")
        if kind not in cls.KINDS:
            raise InterfaceError(f"{where}: 'type' must be one of {', '.join(cls.KINDS)}")
        direction = data.get("direction")
        if direction not in ("in", "out"):
            raise InterfaceError(f"{where}: 'direction' must be in or out, "
                                 f"seen from the module")
        known = {"type", "direction"} | {
            "axi4-stream": set(Stream.__dataclass_fields__),
            "std_ulogic": set(),
            "std_ulogic_vector": {"width"},
        }[kind]
        unknown = set(data) - known
        if unknown:
            raise InterfaceError(f"{where}: unknown keys for {kind}: "
                                 f"{', '.join(sorted(map(str, unknown)))}")
        if kind == "axi4-stream":
            return cls(name, kind, direction, stream=Stream.parse(where, data))
        if kind == "std_ulogic_vector":
            if "width" not in data:
                raise InterfaceError(f"{where}: missing 'width'")
            width = _natural(where, data, "width", 0, 4096)
            if not width:
                raise InterfaceError(f"{where}: 'width' must be positive")
            return cls(name, kind, direction, width=width)
        return cls(name, kind, direction)


@dataclass(frozen=True)
class Interface:
    """Interface of a reconfigurable partition

    Attributes:
        library: Library of the generated units
        entity: Name of the black box entity, with flat ports
        module: Entity every module implements, with record ports
        ports: Ports besides the clock and the reset, in order
    """
    library: str
    entity: str
    module: str
    ports: tuple[Port, ...] = field(default_factory=tuple)

    @classmethod
    def parse(cls, data: Any) -> "Interface":
        """Parse the `interface` key of a description file

        Raises:
            InterfaceError: If it is invalid
        """
        if not isinstance(data, dict):
            raise InterfaceError("'interface' must be a mapping")
        unknown = set(data) - {"library", "entity", "module", "ports"}
        if unknown:
            raise InterfaceError(f"unknown keys: {', '.join(sorted(map(str, unknown)))}")
        for key in ("library", "entity", "ports"):
            if key not in data:
                raise InterfaceError(f"missing '{key}'")
        library = _name("library", data["library"])
        entity = _name("entity", data["entity"])
        module = _name("module", data.get("module", f"{entity}_module"))
        if module == entity:
            raise InterfaceError("'module' and 'entity' must have different names")
        ports = data["ports"]
        if not isinstance(ports, dict) or not ports:
            raise InterfaceError("'ports' must be a non-empty mapping")
        return cls(library, entity, module,
                   tuple(Port.parse(name, p) for name, p in ports.items()))

    @property
    def streams(self) -> list[Port]:
        return [p for p in self.ports if p.stream is not None]
