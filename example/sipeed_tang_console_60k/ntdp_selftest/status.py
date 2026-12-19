"""Dump the NTDP self-test panel and clock rates, optionally acting first.

Run with::

  acrobe run status.py gatecap-XXXXXXXX/gatecap [action...]

where the rack's name comes from ``acrobe info enumerate``.  Actions,
applied in order before the dump:

  reset-tx, reset-rx, glitch, si5351-init   fire the matching tick
  cut, uncut, invert, uninvert              set the line controls
"""

import sys

from acrobe_plugin.gatecap.session import Session


TICKS = {
    "reset-tx": "reset_tx",
    "reset-rx": "reset_rx",
    "glitch": "line_glitch",
    "si5351-init": "si5351_init",
}

CONTROLS = {
    "cut": ("line_cut", 1),
    "uncut": ("line_cut", 0),
    "invert": ("line_invert", 1),
    "uninvert": ("line_invert", 0),
}

COUNTERS = [
    "tx_pps", "rx_pps", "probe_rx_count", "probe_tx_count",
    "ticks", "timed_ticks", "frame_errors", "seq_gaps",
    "steps", "measurements", "sync_losses", "tx_resets", "rx_resets",
]


def signed(value, width):
    if value & (1 << (width - 1)):
        return value - (1 << width)
    return value


class SelfTest:
    def __init__(self, path):
        self.session = Session(path)

    async def run(self, actions):
        await self.session.open()
        panel = self.session.block_by_name("panel")
        rates = self.session.block_by_name("rates")

        for action in actions:
            if action in TICKS:
                await panel.strobe(TICKS[action])
            elif action in CONTROLS:
                name, value = CONTROLS[action]
                await panel.control_write(name, value)
            else:
                sys.exit(f"unknown action {action!r}")

        print("clocks (Hz, against the SoM crystal):")
        for name, rate in (await rates.rates()).items():
            print(f"  {name:8}: {rate}")

        async def status(name, width=None):
            value = await panel.status_read(name)
            return signed(value, width) if width else value

        print(f"PLL locks   : tx {await status('tx_pll_locked')}"
              f" rx {await status('rx_pll_locked')}")
        print(f"SI5351 init : {await status('si5351_done')}")
        print(f"receiver    : synced {await status('rx_synced')}"
              f" locked {await status('rx_locked')}")
        print(f"seconds     : tx {await status('tx_second')}"
              f" rx {await status('rx_second')}")
        print(f"tick offset : {await status('rx_sample', 32)} ns")
        print(f"servo offset: {await status('rx_offset', 32)} ns")
        print(f"servo freq  : {await status('rx_ppb', 24)} ppb")

        probe_rx = await status("probe_rx", 32)
        probe_tx = await status("probe_tx", 32)
        print(f"PPS probes  : rx {probe_rx} ns, tx {probe_tx} ns"
              f" -> receiver lead {(probe_rx - probe_tx) / 2:+.1f} ns,"
              f" probe latency {(probe_rx + probe_tx) / 2:.1f} ns")
        print(f"coarse skew : {await status('coarse_skew', 32)}"
              " controller cycles")

        print("counters    :")
        for name in COUNTERS:
            print(f"  {name:15}: {await status(name)}")


async def main():
    if len(sys.argv) < 2:
        sys.exit("usage: status.py <resource-path> [action...]")
    await SelfTest(sys.argv[1]).run(sys.argv[2:])
