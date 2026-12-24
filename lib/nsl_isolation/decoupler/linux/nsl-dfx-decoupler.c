// SPDX-License-Identifier: GPL-2.0-only
/*
 * FPGA bridge driver for the control registers of a region decoupled by
 * nsl_isolation.decoupler (NSL), as the NSL gbs plugin generates them for a
 * DFX partition (<name>_control).
 *
 * Based on drivers/fpga/xilinx-pr-decoupler.c:
 *   Copyright (c) 2017, National Instruments Corp.
 *   Copyright (c) 2017, Xilinx Inc
 *
 * Registers, 32 bits:
 *   0x0  bit 0: write 1 to decouple, 0 to couple. Reads 1 once the region
 *        is decoupled (interfaces closed at their boundaries, region in
 *        reset), 0 once it is coupled again.
 *   0x4  platform ID: USR_ACCESS of the running bitstream.
 *
 * Unlike the Xilinx decoupler, decoupling here takes time: the region may
 * be asked to finish its work, and every interface closes at a boundary
 * (end of a packet, of a transaction). The bridge waits for it before
 * letting the FPGA manager touch the fabric. If it takes longer than the
 * timeout, the request is withdrawn: the region goes on as if nothing
 * happened, and the load fails with -ETIMEDOUT.
 */

#include <linux/clk.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/kernel.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/property.h>
#include <linux/fpga/fpga-bridge.h>

#define NSL_DFX_CTRL		0x0
#define NSL_DFX_CTRL_DECOUPLE	BIT(0)
#define NSL_DFX_PLATFORM_ID	0x4

#define NSL_DFX_TIMEOUT_MS	1000
#define NSL_DFX_POLL_US		10

struct nsl_dfx_decoupler {
	struct device *dev;
	void __iomem *base;
	u32 timeout_ms;
};

/* Waits for the state register to read decoupled (or not), timeout in ms */
static int nsl_dfx_wait(struct nsl_dfx_decoupler *d, bool decoupled, u32 timeout_ms)
{
	u32 status;

	return readl_poll_timeout(d->base + NSL_DFX_CTRL, status,
				  !!(status & NSL_DFX_CTRL_DECOUPLE) == decoupled,
				  NSL_DFX_POLL_US, timeout_ms * USEC_PER_MSEC);
}

static int nsl_dfx_enable_set(struct fpga_bridge *bridge, bool enable)
{
	struct nsl_dfx_decoupler *d = bridge->priv;
	int err;

	if (enable) {
		writel(0, d->base + NSL_DFX_CTRL);
		err = nsl_dfx_wait(d, false, d->timeout_ms);
		if (err)
			dev_err(d->dev, "region not coupled again after %u ms\n",
				d->timeout_ms);
	} else {
		writel(NSL_DFX_CTRL_DECOUPLE, d->base + NSL_DFX_CTRL);
		err = nsl_dfx_wait(d, true, d->timeout_ms);
		if (err) {
			/*
			 * Give up: withdrawing the request before the region is
			 * decoupled cancels, the region goes on. Should it have
			 * become decoupled meanwhile, this couples it again.
			 */
			writel(0, d->base + NSL_DFX_CTRL);
			if (nsl_dfx_wait(d, false, d->timeout_ms))
				dev_err(d->dev, "region stuck after a cancelled decoupling\n");
			dev_err(d->dev,
				"region not decoupled after %u ms (work not finished, or a packet or transaction not ending): request withdrawn\n",
				d->timeout_ms);
		}
	}

	return err;
}

static int nsl_dfx_enable_show(struct fpga_bridge *bridge)
{
	struct nsl_dfx_decoupler *d = bridge->priv;
	u32 status = readl(d->base + NSL_DFX_CTRL);

	return !(status & NSL_DFX_CTRL_DECOUPLE);
}

static const struct fpga_bridge_ops nsl_dfx_ops = {
	.enable_set = nsl_dfx_enable_set,
	.enable_show = nsl_dfx_enable_show,
};

/* The bridge device's parent is the platform device */
static struct nsl_dfx_decoupler *nsl_dfx_of(struct device *dev)
{
	struct fpga_bridge *bridge = dev_get_drvdata(dev);

	return bridge->priv;
}

static ssize_t platform_id_show(struct device *dev,
				struct device_attribute *attr, char *buf)
{
	u32 id = readl(nsl_dfx_of(dev)->base + NSL_DFX_PLATFORM_ID);

	return sysfs_emit(buf, "%08X\n", id);
}
static DEVICE_ATTR_RO(platform_id);

static ssize_t timeout_ms_show(struct device *dev,
			       struct device_attribute *attr, char *buf)
{
	return sysfs_emit(buf, "%u\n", nsl_dfx_of(dev)->timeout_ms);
}

static ssize_t timeout_ms_store(struct device *dev,
				struct device_attribute *attr,
				const char *buf, size_t count)
{
	u32 value;
	int err;

	err = kstrtou32(buf, 0, &value);
	if (err)
		return err;
	if (!value)
		return -EINVAL;
	nsl_dfx_of(dev)->timeout_ms = value;

	return count;
}
static DEVICE_ATTR_RW(timeout_ms);

static struct attribute *nsl_dfx_attrs[] = {
	&dev_attr_platform_id.attr,
	&dev_attr_timeout_ms.attr,
	NULL,
};
ATTRIBUTE_GROUPS(nsl_dfx);

static int nsl_dfx_probe(struct platform_device *pdev)
{
	struct nsl_dfx_decoupler *d;
	struct fpga_bridge *br;
	struct clk *clk;

	d = devm_kzalloc(&pdev->dev, sizeof(*d), GFP_KERNEL);
	if (!d)
		return -ENOMEM;
	d->dev = &pdev->dev;

	d->base = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(d->base))
		return PTR_ERR(d->base);

	d->timeout_ms = NSL_DFX_TIMEOUT_MS;
	device_property_read_u32(&pdev->dev, "nsl,timeout-ms", &d->timeout_ms);
	if (!d->timeout_ms)
		return dev_err_probe(&pdev->dev, -EINVAL, "nsl,timeout-ms may not be 0\n");

	/*
	 * The registers are in the fabric, on its clock: held enabled as
	 * long as the device is bound. Not enabled around each access as
	 * the Xilinx driver does: often the clock of the whole static
	 * design, it would be gated between accesses whenever this driver
	 * is its only user.
	 */
	clk = devm_clk_get_optional_enabled(&pdev->dev, "aclk");
	if (IS_ERR(clk))
		return dev_err_probe(&pdev->dev, PTR_ERR(clk), "input clock not found\n");

	br = fpga_bridge_register(&pdev->dev, "NSL DFX decoupler", &nsl_dfx_ops, d);
	if (IS_ERR(br))
		return dev_err_probe(&pdev->dev, PTR_ERR(br), "unable to register the bridge\n");

	platform_set_drvdata(pdev, br);
	dev_info(&pdev->dev, "timeout %u ms\n", d->timeout_ms);

	return 0;
}

static void nsl_dfx_remove(struct platform_device *pdev)
{
	fpga_bridge_unregister(platform_get_drvdata(pdev));
}

static const struct of_device_id nsl_dfx_of_match[] = {
	{ .compatible = "nsl,dfx-decoupler" },
	{},
};
MODULE_DEVICE_TABLE(of, nsl_dfx_of_match);

static struct platform_driver nsl_dfx_driver = {
	.probe = nsl_dfx_probe,
	.remove = nsl_dfx_remove,
	.driver = {
		.name = "nsl_dfx_decoupler",
		.of_match_table = nsl_dfx_of_match,
		.dev_groups = nsl_dfx_groups,
	},
};

module_platform_driver(nsl_dfx_driver);

MODULE_DESCRIPTION("NSL DFX decoupler, with handshake");
MODULE_LICENSE("GPL v2");
