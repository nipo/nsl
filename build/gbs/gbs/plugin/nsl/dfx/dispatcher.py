"""Scheduling of the generation of the units around DFX partitions"""

from __future__ import annotations

from gbs.base import BaseDispatcher
from gbs.build.task import BuildError, ResourceTypology

from . import vhdl
from .repository import DESCRIPTION_TYPE, PLATFORM_TYPE, description_read
from .task import DfxGenerateTask

__all__ = ["DfxGenerateDispatcher"]


class DfxGenerateDispatcher(BaseDispatcher):
    """One generation task per described partition

    As for gatecap racks, everything happens in the constructor: the
    generated files have to be pending before any HDL dispatcher takes
    its sources.

    Only the files of the partitions the project resolved are made
    pending. The others are still declared and registered with the build
    context, as the HDL of their partition: a DFX platform resolves its
    reference modules apart from the static design, and finds the module
    wrapper there.
    """

    NAME = "nsl-dfx-generate"
    OUTPUT_DIRECTORY = "nsl_dfx"

    def __init__(self, context):
        super().__init__(context, name=self.NAME, tool_name="nsl")
        fileset = context.source_fileset
        resolved = set(fileset.partitions) if fileset is not None else set()
        libraries = set()

        # Description files first: a project may have both the description
        # of a partition and a package of it, its own build of the platform
        sources = sorted(context.filter_pending(file_type=[DESCRIPTION_TYPE, PLATFORM_TYPE]),
                         key=lambda r: (r.file_type != DESCRIPTION_TYPE, str(r.path)))
        for source in sources:
            if source.file_type == PLATFORM_TYPE and not source.path.is_file():
                continue  # built by another output group, not loaded through us
            try:
                interfaces = description_read(source.path)
            except Exception as e:
                if source.file_type == PLATFORM_TYPE:
                    continue  # a package used without its generated units
                raise BuildError(str(e)) from e
            for where, interface in interfaces:
                if not set(vhdl.partition_names(interface).values()) & resolved:
                    continue
                if interface.library in libraries and source.file_type == PLATFORM_TYPE:
                    continue
                if interface.library in libraries:
                    raise BuildError(f"{where}: library {interface.library} is "
                                     f"described twice")
                libraries.add(interface.library)
                self.generate(source, where, interface, resolved)

    async def process(self):
        pass

    def get_clean_paths(self):
        return {self.context.output_path / self.OUTPUT_DIRECTORY}

    def generate(self, source, where, interface, resolved):
        directory = self.context.output_path / self.OUTPUT_DIRECTORY
        names = vhdl.partition_files(interface)
        libraries = vhdl.partition_libraries(interface)
        outputs = {}
        for partition in vhdl.PARTITIONS:
            outputs[partition] = self.context.get_resource(
                path=directory / libraries[partition] / names[partition],
                file_type="vhdl",
                library=libraries[partition],
                typology=ResourceTypology.INTERMEDIATE,
                generated_by=self.name)

        # Analysed after the NSL libraries they use, and the package first
        nsl = set()
        for deps in vhdl.DEPENDENCIES.values():
            for dep in deps:
                nsl.update(self.context.filter_pending(file_type="vhdl",
                                                       library=dep.split(".", 1)[0]))
        # A task adds its outputs at the end of the queue: place them
        # afterwards, at the place of the description, which is where
        # the sources of the library that use them expect them.
        task = DfxGenerateTask(self, source, interface, where, list(outputs.values()),
                               consume=False)
        register = getattr(self.context, "generated_sources_register", None)
        # The black box of the static design: the DFX flow finds the cell
        # of the partition by its entity
        cell_register = getattr(self.context, "dfx_cell_register", None)
        if cell_register is not None and source.file_type == DESCRIPTION_TYPE:
            cell_register(source.path, vhdl.partition_units(interface)["rm"])
        partitions = vhdl.partition_names(interface)
        for partition, output in outputs.items():
            name = partitions[partition]
            if register is not None:
                register(name, [output])
            if name in resolved:
                dependencies = set(nsl)
                if partition != "pkg":
                    dependencies.add(outputs["pkg"])
                if partition == "partition":
                    dependencies.add(outputs["control"])
                self.context.add_pending(output, source_dependencies=dependencies,
                                         before=source)
            else:
                self.context.remove_pending(output.path)
        # The description is the source of partitions of up to two
        # libraries, and gbs gave it the library of one of them. It is no
        # HDL: without a library, it adds no false dependency between
        # them, the generated units have the real ones.
        source.library = None
        if source.file_type == DESCRIPTION_TYPE:
            task.add_input(source, consume=True)
        self.info(f"DFX partition {interface.entity} generated in library "
                  f"{interface.library} from {where}")
