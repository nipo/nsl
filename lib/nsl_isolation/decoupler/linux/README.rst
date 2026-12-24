Linux driver
============

``nsl-dfx-decoupler.c`` is an FPGA bridge driver for the control
registers of a decoupled region (``<name>_control`` of the NSL gbs
plugin): compatible ``"nsl,dfx-decoupler"``, binding in
``nsl,dfx-decoupler.yaml``. It is based on the Xilinx PR decoupler
driver, with a handshake: before the FPGA manager touches the fabric,
it waits for the region to report decoupled.

Why
---

The Xilinx driver writes the decouple bit and returns: the kernel loads
the bitstream at once. With ``nsl_isolation.decoupler``, decoupling
takes time (the region may finish its work, interfaces close at the
end of a packet or transaction). Reconfiguring before it is done would
reach a region still connected.

Behaviour
---------

* Disable (before a load): write 1, poll until the register reads 1.
* Enable (after a load): write 0, poll until it reads 0.
* Either takes at most ``nsl,timeout-ms`` (default 1000), also in sysfs
  as ``timeout_ms``. On timeout while decoupling, the driver withdraws
  the request: the region was not reset and goes on, and the load fails
  with ``-ETIMEDOUT``, the old module still in place.
* sysfs ``platform_id``: register 0x4, the platform ID of the running
  bitstream, as eight hex digits. Compare it with the ``UserID`` of a
  partial bitstream before loading it.

Building
--------

Out of tree, against the kernel of the target::

  make -C <kernel build dir> ARCH=arm64 CROSS_COMPILE=<prefix> \
       M=$PWD MO=<output dir> modules

``MO`` keeps build products out of the source tree (Linux 6.13 and
later; without it, they are written here). Then ``insmod
nsl-dfx-decoupler.ko``, or package it with the image. The kernel needs
``CONFIG_FPGA_BRIDGE`` and ``CONFIG_FPGA_REGION``.

Loading
-------

The FPGA region calls the bridge when an overlay naming a bitstream is
applied (``firmware-name``, ``fpga-bridges`` pointing at the decoupler
node, ``partial-fpga-config``), as fpgautil does::

    fpgautil -R -n accel
    fpgautil -b rm.bit -o rm.dtbo -f Partial -n accel || echo "not loaded"

Pitfalls on the user side, seen with Linux 6.18 and Xilinx tools
(xlnx-rel-v2026.1):

* fpgautil exits 0 whatever happens, a rejected overlay included (this
  driver timing out). Two patches make it exit 1 then, and take its
  options in any order: in the board's Buildroot tree,
  ``patches/global/xilinx-fpgautil``. A failure is also shown by
  "Failed to apply Overlay" on its output, and the overlay's ``path``
  in configfs reading back empty.
* ``-f Partial`` is needed even though the overlay has
  ``partial-fpga-config``: the Xilinx kernel loads the firmware with the
  flags of the FPGA manager (``/sys/class/fpga_manager/fpga0/flags``,
  which fpgautil writes; ``fpga_mgr_firmware_load`` copies them over
  those of the region). Left at full, as after the full bitstream, a
  partial bitstream is loaded as a full one: the PL is reset under the
  static design and the PMU firmware hangs. Whatever applies an overlay
  without fpgautil must write ``1`` there first.
* Writing the overlay through configfs by hand: its ``status`` file
  says ``applied`` even after a failure (the overlay core returns a
  changeset ID either way). An empty ``dtbo`` (or ``path``), read back,
  tells a failure. Remove the overlay item then: the region already
  released its bridges.

Removing an applied overlay (``fpgautil -R``) decouples too, and leaves
the region so until the next load. With a packet or transaction that
does not end, that also waits for the timeout; the kernel ignores the
failure there, the overlay is removed, the region stays coupled and the
module running, and the next load is refused in turn.
