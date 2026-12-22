"""A DFX partition description seen as a gbs repository

The description file of a partition, or a platform package holding it,
is declared as a repository; the units around the partition are then
ordinary dependencies::

    repositories:
      - path: accelerator.dfx.yaml     # or platform/platform.zip
        loader: nsl-dfx-partition

    root:
      deps:
        - accel.accelerator            # static design
        # or accel.accelerator_rm      # module build

The repository has partitions in the library named in the description,
which is that of the modules, each one named after the unit it has:
``<entity>_pkg`` (configurations and components), ``<entity>_control``
(control registers), ``<entity>_rm`` (module side) and ``<entity>``
(static side), which may be in another library. Other repositories may
have partitions of the same libraries. The source of these partitions is
the description itself, from which the dispatcher generates the VHDL;
their dependencies are the NSL partitions it needs.

A platform package is a zip with a manifest.json and, for each partition
described by a file, ``<partition>/description.yaml``. The partitions
of a package have the package itself as source, of type dfx-platform,
so that a module build only names ``<library>.<entity>`` and its own
sources.
"""

from __future__ import annotations
import zipfile
from pathlib import Path

import yaml

from gbs.repository.loader import LoadError, RepositoryLoader
from gbs.repository.model import Partition, Repository, SourceFile

from .description import Interface, InterfaceError
from .vhdl import dependencies, partition_names

__all__ = ["DfxPartitionLoader", "DfxPartitionRepository", "description_read",
           "DESCRIPTION_TYPE", "PLATFORM_TYPE"]

DESCRIPTION_TYPE = "nsl-dfx-partition"
PLATFORM_TYPE = "dfx-platform"
PACKAGE_MEMBER = "description.yaml"


def description_read(path: Path) -> list[tuple[str, Interface]]:
    """Interfaces of a description file or of a platform package

    Returns:
        (where, interface) for each described partition, where being
        the name of the file or of the package member

    Raises:
        LoadError: If no interface is found or one is invalid
    """
    texts = []
    try:
        if zipfile.is_zipfile(path):
            with zipfile.ZipFile(path) as zf:
                for member in sorted(zf.namelist()):
                    if member.count("/") == 1 and member.endswith("/" + PACKAGE_MEMBER):
                        texts.append((f"{path}:{member}", zf.read(member).decode()))
            if not texts:
                raise LoadError(f"{path}: the platform package describes no partition "
                                f"interface")
        else:
            texts.append((str(path), path.read_text()))
    except OSError as e:
        raise LoadError(f"{path}: {e.strerror}")

    interfaces = []
    for where, text in texts:
        try:
            data = yaml.safe_load(text)
        except yaml.YAMLError as e:
            raise LoadError(f"{where}: invalid YAML: {e}")
        if not isinstance(data, dict) or "interface" not in data:
            raise LoadError(f"{where}: no 'interface' in the partition description")
        try:
            interfaces.append((where, Interface.parse(data["interface"])))
        except InterfaceError as e:
            raise LoadError(f"{where}: interface: {e}")
    return interfaces


class DfxPartitionRepository(Repository):
    """The libraries of the partitions a file describes"""

    def __init__(self, path: Path, interfaces: list[Interface], platform: bool):
        names = ", ".join(i.library for i in interfaces)
        super().__init__(f"dfx({names})", path.parent)
        self.path = path
        self.interfaces = interfaces
        # Partition name to (interface, role)
        self.roles = {}
        for interface in interfaces:
            for role, name in partition_names(interface).items():
                self.roles[name] = (interface, role)
        self.platform = platform
        self.definition_files = []

    def file_types(self):
        return {PLATFORM_TYPE} if self.platform else {DESCRIPTION_TYPE}

    def partition_lookup(self, partition_name, filter_vars):
        found = self.roles.get(partition_name)
        if found is None:
            return None
        interface, role = found
        deps = dependencies(interface, role)
        # A package is already the dfx-platform source of module builds,
        # and resources are singletons by path: it stands for the
        # description too, the dispatcher reads it without consuming it.
        file_type = PLATFORM_TYPE if self.platform else DESCRIPTION_TYPE
        sources = [SourceFile(path=self.path, file_type=file_type)]
        return Partition(name=partition_name, sources=sources, deps=deps)


class DfxPartitionLoader(RepositoryLoader):
    """Reads a partition description, or a platform package"""

    LOADER_NAME = "nsl-dfx-partition"

    def load(self):
        path = Path(self.path).resolve()
        if not path.is_file():
            raise LoadError(f"{path}: no such partition description or platform package")
        interfaces = [i for _, i in description_read(path)]
        libraries = [i.library for i in interfaces]
        if len(set(libraries)) != len(libraries):
            raise LoadError(f"{path}: several partitions use the same library")
        names = [n for i in interfaces for n in partition_names(i).values()]
        if len(set(names)) != len(names):
            raise LoadError(f"{path}: several partitions generate the same unit")
        return DfxPartitionRepository(path, interfaces, zipfile.is_zipfile(path))
