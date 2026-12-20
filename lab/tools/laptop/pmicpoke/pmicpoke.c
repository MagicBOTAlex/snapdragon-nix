// SPDX-License-Identifier: GPL-2.0
/*
 * pmicpoke: lab-only register access to two PM8550 (SPMI SID 1) blocks, for the
 * IR-illuminator bring-up without a reboot (regmap debugfs is read-only).
 *
 *   echo "0xee4a 0x05" > /sys/kernel/debug/pmicpoke     write one register
 *   echo "0xee4a"      > /sys/kernel/debug/pmicpoke     select a register to read
 *   cat /sys/kernel/debug/pmicpoke                      read the selected register
 *
 * Only these addresses are accepted, everything else is refused:
 *   0xee3e-0xee7f  flash LED module control (CHAN_TIMER, ITARGET, IRES, CHAN_STROBE, CHAN_EN, ...)
 *   0x8840-0x8846  PM8550 GPIO1 (mode, vin, pull, in, out-src, out-ctl, en)
 *
 * The regmap is the one of the SPMI PMIC device that owns the flash LED node
 * ("qcom,pm8550-flash-led"), i.e. the same regmap leds-qcom-flash uses.
 */
#include <linux/debugfs.h>
#include <linux/kernel.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/of_platform.h>
#include <linux/platform_device.h>
#include <linux/regmap.h>
#include <linux/uaccess.h>

static struct regmap *pp_map;
static struct dentry *pp_dir;
static struct platform_device *pp_pdev;
static unsigned int pp_sel = 0xee4a;

static bool pp_allowed(unsigned int reg)
{
	return (reg >= 0xee3e && reg <= 0xee7f) || (reg >= 0x8840 && reg <= 0x8846);
}

static ssize_t pp_write(struct file *f, const char __user *ubuf, size_t len,
			loff_t *ppos)
{
	char buf[32];
	unsigned int reg, val;
	int n, ret;

	if (len >= sizeof(buf))
		return -EINVAL;
	if (copy_from_user(buf, ubuf, len))
		return -EFAULT;
	buf[len] = '\0';

	n = sscanf(buf, "%i %i", &reg, &val);
	if (n < 1 || !pp_allowed(reg) || (n == 2 && val > 0xff))
		return -EINVAL;

	pp_sel = reg;
	if (n == 2) {
		ret = regmap_write(pp_map, reg, val);
		if (ret)
			return ret;
		pr_info("pmicpoke: %#06x <- %#04x\n", reg, val);
	}
	return len;
}

static ssize_t pp_read(struct file *f, char __user *ubuf, size_t len,
		       loff_t *ppos)
{
	char buf[32];
	unsigned int val;
	int ret, n;

	ret = regmap_read(pp_map, pp_sel, &val);
	if (ret)
		return ret;
	n = scnprintf(buf, sizeof(buf), "%#06x: %#04x\n", pp_sel, val);
	return simple_read_from_buffer(ubuf, len, ppos, buf, n);
}

static const struct file_operations pp_fops = {
	.owner = THIS_MODULE,
	.write = pp_write,
	.read = pp_read,
	.llseek = default_llseek,
};

static int __init pp_init(void)
{
	struct device_node *np;

	np = of_find_compatible_node(NULL, NULL, "qcom,pm8550-flash-led");
	if (!np)
		return -ENODEV;
	pp_pdev = of_find_device_by_node(np);
	of_node_put(np);
	if (!pp_pdev || !pp_pdev->dev.parent)
		return -ENODEV;

	pp_map = dev_get_regmap(pp_pdev->dev.parent, NULL);
	if (!pp_map) {
		put_device(&pp_pdev->dev);
		return -ENODEV;
	}

	pp_dir = debugfs_create_file("pmicpoke", 0600, NULL, NULL, &pp_fops);
	pr_info("pmicpoke: ready on %s\n", dev_name(pp_pdev->dev.parent));
	return 0;
}

static void __exit pp_exit(void)
{
	debugfs_remove(pp_dir);
	put_device(&pp_pdev->dev);
}

module_init(pp_init);
module_exit(pp_exit);
MODULE_DESCRIPTION("Lab-only PM8550 flash/GPIO1 register poke");
MODULE_LICENSE("GPL");
