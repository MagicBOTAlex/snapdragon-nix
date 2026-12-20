// SPDX-License-Identifier: GPL-2.0-only
/*
 * RTC-class wake alarm on the EL1 physical generic timer (CNTP).
 *
 * On the Acer Aspire 14 AI (X1P42100) the PMIC RTC alarm belongs to the ADSP,
 * so rtc-pm8xxx has no alarm and nothing can wake s2idle at a set time.
 * systemd's suspend-then-hibernate (CLOCK_BOOTTIME_ALARM) and rtcwake need one.
 *
 * Linux at EL1 uses the virtual timer (CNTV), so CNTP is free. TrustZone's
 * CPU_SUSPEND path carries an armed CNTP deadline into the always-on wake
 * timer, so a CNTP deadline wakes the SoC from s2idle (measured: the CPU
 * subsystem leaves sleep 2 ticks after CVAL).
 *
 * Time base: system time. The alarm arms CNTP on CPU 0 for (alarm - now).
 * It wakes s2idle and fires while running; it does not survive poweroff or
 * hibernation (CNTP is lost when the SoC powers down).
 */
#include <linux/interrupt.h>
#include <linux/irq.h>
#include <linux/kernel.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/of_irq.h>
#include <linux/percpu.h>
#include <linux/platform_device.h>
#include <linux/pm_wakeup.h>
#include <linux/rtc.h>
#include <linux/smp.h>
#include <linux/suspend.h>
#include <linux/timekeeping.h>
#include <asm/sysreg.h>
#include <asm/virt.h>

#define CNTP_CTL_ENABLE		BIT(0)
#define CNTP_CTL_IMASK		BIT(1)
#define CNTP_CTL_ISTATUS	BIT(2)
#define ARCH_TIMER_PHYS_NONSECURE_IDX	1
#define CNTPRTC_CPU		0

struct cntprtc {
	struct rtc_device *rtc;
	int irq;
	int __percpu *percpu_dev;
	time64_t alarm;		/* absolute, seconds since epoch */
	bool alarm_enabled;
	u64 fires;
};

static struct cntprtc *the;
static struct platform_device *cntprtc_pdev;

struct arm_args {
	u64 ticks;
};

static void cntp_arm_local(void *arg)
{
	struct arm_args *a = arg;

	write_sysreg(CNTP_CTL_IMASK, cntp_ctl_el0);
	write_sysreg(read_sysreg(cntpct_el0) + a->ticks, cntp_cval_el0);
	isb();
	write_sysreg(CNTP_CTL_ENABLE, cntp_ctl_el0);
	isb();
	enable_percpu_irq(the->irq, IRQ_TYPE_NONE);
}

static void cntp_disarm_local(void *arg)
{
	write_sysreg(CNTP_CTL_IMASK, cntp_ctl_el0);
	isb();
}

static void cntp_irq_off_local(void *arg)
{
	disable_percpu_irq(*(int *)arg);
}

static int cntprtc_program(struct cntprtc *c)
{
	struct arm_args a;
	time64_t now = ktime_get_real_seconds();

	if (!c->alarm_enabled)
		return smp_call_function_single(CNTPRTC_CPU, cntp_disarm_local, NULL, 1);
	/* a past or current alarm fires on the next tick */
	a.ticks = c->alarm > now ? (u64)(c->alarm - now) * read_sysreg(cntfrq_el0) : 1;
	return smp_call_function_single(CNTPRTC_CPU, cntp_arm_local, &a, 1);
}

static irqreturn_t cntprtc_irq(int irq, void *dev)
{
	if (!(read_sysreg(cntp_ctl_el0) & CNTP_CTL_ISTATUS))
		return IRQ_NONE;
	write_sysreg(CNTP_CTL_IMASK, cntp_ctl_el0);	/* one shot */
	isb();
	the->fires++;
	the->alarm_enabled = false;
	rtc_update_irq(the->rtc, 1, RTC_AF | RTC_IRQF);
	pm_system_wakeup();
	return IRQ_HANDLED;
}

static int cntprtc_read_time(struct device *dev, struct rtc_time *tm)
{
	rtc_time64_to_tm(ktime_get_real_seconds(), tm);
	return 0;
}

static int cntprtc_read_alarm(struct device *dev, struct rtc_wkalrm *alrm)
{
	struct cntprtc *c = dev_get_drvdata(dev);

	rtc_time64_to_tm(c->alarm, &alrm->time);
	alrm->enabled = c->alarm_enabled;
	alrm->pending = !!(read_sysreg(cntp_ctl_el0) & CNTP_CTL_ISTATUS);
	return 0;
}

static int cntprtc_set_alarm(struct device *dev, struct rtc_wkalrm *alrm)
{
	struct cntprtc *c = dev_get_drvdata(dev);

	c->alarm = rtc_tm_to_time64(&alrm->time);
	c->alarm_enabled = alrm->enabled;
	return cntprtc_program(c);
}

static int cntprtc_alarm_irq_enable(struct device *dev, unsigned int enabled)
{
	struct cntprtc *c = dev_get_drvdata(dev);

	c->alarm_enabled = enabled;
	return cntprtc_program(c);
}

static const struct rtc_class_ops cntprtc_ops = {
	.read_time = cntprtc_read_time,
	.read_alarm = cntprtc_read_alarm,
	.set_alarm = cntprtc_set_alarm,
	.alarm_irq_enable = cntprtc_alarm_irq_enable,
};

static int cntprtc_probe(struct platform_device *pdev)
{
	struct device_node *np;
	struct cntprtc *c;
	int ret;

	/* At EL2 the kernel's own timer is the physical one: leave it alone. */
	if (is_kernel_in_hyp_mode())
		return -ENODEV;

	c = devm_kzalloc(&pdev->dev, sizeof(*c), GFP_KERNEL);
	if (!c)
		return -ENOMEM;
	np = of_find_compatible_node(NULL, NULL, "arm,armv8-timer");
	if (!np)
		return -ENODEV;
	c->irq = irq_of_parse_and_map(np, ARCH_TIMER_PHYS_NONSECURE_IDX);
	of_node_put(np);
	if (c->irq <= 0)
		return -ENXIO;
	c->percpu_dev = alloc_percpu(int);
	if (!c->percpu_dev)
		return -ENOMEM;
	the = c;
	platform_set_drvdata(pdev, c);
	smp_call_function_single(CNTPRTC_CPU, cntp_disarm_local, NULL, 1);
	/* per-CPU IRQs are IRQF_PERCPU | IRQF_NO_SUSPEND: live through s2idle */
	ret = request_percpu_irq(c->irq, cntprtc_irq, "rtc-cntp", c->percpu_dev);
	if (ret)
		goto err_free;

	device_init_wakeup(&pdev->dev, true);
	c->rtc = devm_rtc_allocate_device(&pdev->dev);
	if (IS_ERR(c->rtc)) {
		ret = PTR_ERR(c->rtc);
		goto err_irq;
	}
	c->rtc->ops = &cntprtc_ops;
	c->rtc->range_min = 0;
	c->rtc->range_max = U32_MAX;
	clear_bit(RTC_FEATURE_UPDATE_INTERRUPT, c->rtc->features);
	ret = devm_rtc_register_device(c->rtc);
	if (ret)
		goto err_irq;
	return 0;

err_irq:
	free_percpu_irq(c->irq, c->percpu_dev);
err_free:
	free_percpu(c->percpu_dev);
	the = NULL;
	return ret;
}

static void cntprtc_remove(struct platform_device *pdev)
{
	struct cntprtc *c = platform_get_drvdata(pdev);

	smp_call_function_single(CNTPRTC_CPU, cntp_disarm_local, NULL, 1);
	smp_call_function_single(CNTPRTC_CPU, cntp_irq_off_local, &c->irq, 1);
	free_percpu_irq(c->irq, c->percpu_dev);
	free_percpu(c->percpu_dev);
	device_init_wakeup(&pdev->dev, false);
	the = NULL;
}

static struct platform_driver cntprtc_driver = {
	.probe = cntprtc_probe,
	.remove = cntprtc_remove,
	.driver = { .name = "cntp-rtc" },
};

static int __init cntprtc_init(void)
{
	int ret = platform_driver_register(&cntprtc_driver);

	if (ret)
		return ret;
	cntprtc_pdev = platform_device_register_simple("cntp-rtc", -1, NULL, 0);
	if (IS_ERR(cntprtc_pdev)) {
		platform_driver_unregister(&cntprtc_driver);
		return PTR_ERR(cntprtc_pdev);
	}
	return 0;
}

static void __exit cntprtc_exit(void)
{
	platform_device_unregister(cntprtc_pdev);
	platform_driver_unregister(&cntprtc_driver);
}

module_init(cntprtc_init);
module_exit(cntprtc_exit);
/* register after the PMIC RTC, so that one stays rtc0 (/dev/rtc) */
MODULE_SOFTDEP("pre: rtc_pm8xxx");
MODULE_DESCRIPTION("RTC wake alarm on the EL1 physical generic timer (CNTP)");
MODULE_LICENSE("GPL");
