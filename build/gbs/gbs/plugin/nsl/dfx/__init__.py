"""Units around DFX reconfigurable partitions, generated from their description

See :mod:`.repository` for the way a project declares them, :mod:`.vhdl`
for what is generated.
"""

from gbs.base import BaseBackend, BasePass

from .repository import DESCRIPTION_TYPE

__all__ = ["DfxGenerateBackend", "DfxGeneratePass"]


class DfxGeneratePass(BasePass):
    """A partition description in, VHDL out

    No behaviour: it tells the planner that the description type has a
    consumer producing VHDL. The plugin's generic dispatcher does the work.
    """

    name = "nsl-dfx-generate"
    input_types = {DESCRIPTION_TYPE}
    output_types = {"vhdl"}
    types_with_library = {DESCRIPTION_TYPE, "vhdl"}


class DfxGenerateBackend(BaseBackend):
    """Contributes the generation pass to any plan wanting VHDL"""

    NAME = "gbs.plugin.nsl.dfx"

    def __init__(self):
        super().__init__(self.NAME)

    def contribute_passes(self, config, output_types, project_config=None,
                          gbs_config=None):
        if "vhdl" not in output_types:
            return []
        return [DfxGeneratePass(config, project_config, gbs_config)]
