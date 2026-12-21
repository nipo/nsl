"""Writing of the VHDL around a reconfigurable partition"""

from __future__ import annotations

from gbs.build.task import Task

from . import vhdl
from .description import Interface


class DfxGenerateTask(Task):
    """Renders the units of one interface onto their resources"""

    def __init__(self, dispatcher, source, interface: Interface, where: str,
                 outputs: list, consume: bool):
        super().__init__(dispatcher, name=f"nsl_dfx_generate_{interface.library}",
                         inputs=[], outputs=outputs,
                         description=f"generate the units of DFX partition "
                                     f"{interface.entity}")
        self.add_input(source, consume=consume)
        self.interface = interface
        self.where = where

    async def work(self):
        rendered = vhdl.files(self.interface, self.where)
        for output in self.outputs:
            output.path.parent.mkdir(parents=True, exist_ok=True)
            output.path.write_text(rendered[output.path.name])
            self.debug(f"wrote {output.path}")
