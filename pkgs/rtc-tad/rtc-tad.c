// SPDX-License-Identifier: GPL-2.0-only
/*
 * RTC-class wake alarm for power-off and hibernation on the Acer Aspire 14 AI
 * (X1P42100): the ADSP battery manager's time-and-alarm device (TAD), reached
 * over pmic_glink.
 *
 * The PMIC RTC alarm belongs to the ADSP (the DT says qcom,no-alarm). Its
 * battery manager implements the two ACPI time-and-alarm timers on it, AC (0)
 * and DC (1), with their state in PMIC SDAM, so an armed timer survives
 * power-off. When the alarm fires with the machine off the PMIC powers it on.
 * UEFI then boots, except when only the AC timer owned the alarm and no
 * charger is attached; this driver arms both timers, so the machine starts
 * on the charger and on battery.
 *
 * While an OS runs the battery manager ignores an expired timer (and clears
 * it), so the alarm cannot wake s2idle: rtc-cntp does that. This RTC is
 * wakeup-only: `rtcwake -d rtcN -m off|disk -s SECS`, or the wakealarm sysfs
 * file before `systemctl poweroff/hibernate`.
 *
 * Interface (owner 0x8010, type request/response): request
 * {hdr, timer, value}, response {hdr, result}. Opcodes: 0x60 get wake status,
 * 0x63 set timer value (seconds from now; 0xffffffff disables; 0 sets a
 * sticky retention flag in the firmware and is never sent), 0x65 get timer
 * value (seconds left, 0xffffffff when idle).
 *
 * Time base: system time (the PMIC RTC, rtc0, is the same clock).
 */
#include <linux/auxiliary_bus.h>
#include <linux/completion.h>
#include <linux/device.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/platform_device.h>
#include <linux/pm_wakeup.h>
#include <linux/rtc.h>
#include <linux/slab.h>
#include <linux/soc/qcom/pdr.h>
#include <linux/soc/qcom/pmic_glink.h>
#include <linux/timekeeping.h>

#define TAD_OWNER		0x8010
#define TAD_OP_GWS		0x60
#define TAD_OP_STV		0x63
#define TAD_OP_TIV		0x65
#define TAD_TIMER_AC		0
#define TAD_TIMER_DC		1
#define TAD_DISABLED		0xffffffffU
#define TAD_TIMEOUT_MS		2000
/* never send 0 (sticky retention flag); a power-off takes a few seconds anyway */
#define TAD_MIN_SECONDS		2

struct tad_req {
	struct pmic_glink_hdr hdr;
	__le32 timer;
	__le32 value;
};

struct tad_resp {
	struct pmic_glink_hdr hdr;
	__le32 result;
};

struct rtc_tad {
	struct device *dev;
	struct pmic_glink_client *client;
	struct rtc_device *rtc;
	struct mutex lock;		/* one request at a time */
	struct completion done;
	struct tad_resp resp;
	size_t resp_len;
	int state;			/* SERVREG_SERVICE_STATE_* of the ADSP */
	time64_t alarm;			/* absolute, seconds since the epoch */
	bool enabled;
};

static struct auxiliary_device *tad_adev;

static void rtc_tad_cb(const void *data, size_t len, void *priv)
{
	struct rtc_tad *t = priv;

	t->resp_len = min(len, sizeof(t->resp));
	memcpy(&t->resp, data, t->resp_len);
	complete(&t->done);
}

static void rtc_tad_pdr(void *priv, int state)
{
	struct rtc_tad *t = priv;

	WRITE_ONCE(t->state, state);
}

/* Caller holds t->lock. */
static int rtc_tad_cmd(struct rtc_tad *t, u32 op, u32 timer, u32 value, u32 *result)
{
	struct tad_req req = {
		.hdr.owner = cpu_to_le32(TAD_OWNER),
		.hdr.type = cpu_to_le32(PMIC_GLINK_REQ_RESP),
		.hdr.opcode = cpu_to_le32(op),
		.timer = cpu_to_le32(timer),
		.value = cpu_to_le32(value),
	};
	int ret;

	if (READ_ONCE(t->state) != SERVREG_SERVICE_STATE_UP)
		return -ENOTCONN;

	reinit_completion(&t->done);
	t->resp_len = 0;
	ret = pmic_glink_send(t->client, &req, sizeof(req));
	if (ret)
		return ret;
	if (!wait_for_completion_timeout(&t->done, msecs_to_jiffies(TAD_TIMEOUT_MS)))
		return -ETIMEDOUT;
	if (t->resp_len < sizeof(t->resp) || le32_to_cpu(t->resp.hdr.opcode) != op)
		return -EIO;

	*result = le32_to_cpu(t->resp.result);
	return 0;
}

/* Set both timers to @seconds from now (TAD_DISABLED disarms). Caller holds t->lock. */
static int rtc_tad_set_timers(struct rtc_tad *t, u32 seconds)
{
	u32 timer, status;
	int ret;

	for (timer = TAD_TIMER_AC; timer <= TAD_TIMER_DC; timer++) {
		ret = rtc_tad_cmd(t, TAD_OP_STV, timer, seconds, &status);
		if (ret)
			return ret;
		if (status) {
			dev_err(t->dev, "set timer %u to %u s: status %#x\n", timer, seconds, status);
			return -EIO;
		}
	}
	return 0;
}

static int rtc_tad_program(struct rtc_tad *t)
{
	time64_t now = ktime_get_real_seconds();
	time64_t left;

	if (!t->enabled)
		return rtc_tad_set_timers(t, TAD_DISABLED);

	left = t->alarm - now;
	left = clamp_t(time64_t, left, TAD_MIN_SECONDS, TAD_DISABLED - 1);
	return rtc_tad_set_timers(t, left);
}

static int rtc_tad_read_time(struct device *dev, struct rtc_time *tm)
{
	rtc_time64_to_tm(ktime_get_real_seconds(), tm);
	return 0;
}

static int rtc_tad_read_alarm(struct device *dev, struct rtc_wkalrm *alrm)
{
	struct rtc_tad *t = dev_get_drvdata(dev);
	u32 timer, left, soonest = TAD_DISABLED, status;
	int ret;

	guard(mutex)(&t->lock);
	for (timer = TAD_TIMER_AC; timer <= TAD_TIMER_DC; timer++) {
		ret = rtc_tad_cmd(t, TAD_OP_TIV, timer, 0, &left);
		if (ret)
			return ret;
		soonest = min(soonest, left);
	}
	alrm->enabled = soonest != TAD_DISABLED;
	rtc_time64_to_tm(alrm->enabled ? ktime_get_real_seconds() + soonest : t->alarm,
			 &alrm->time);

	ret = rtc_tad_cmd(t, TAD_OP_GWS, TAD_TIMER_AC, 0, &status);
	alrm->pending = !ret && (status & BIT(0));
	return 0;
}

static int rtc_tad_set_alarm(struct device *dev, struct rtc_wkalrm *alrm)
{
	struct rtc_tad *t = dev_get_drvdata(dev);

	guard(mutex)(&t->lock);
	t->alarm = rtc_tm_to_time64(&alrm->time);
	t->enabled = alrm->enabled;
	return rtc_tad_program(t);
}

static int rtc_tad_alarm_irq_enable(struct device *dev, unsigned int enabled)
{
	struct rtc_tad *t = dev_get_drvdata(dev);

	guard(mutex)(&t->lock);
	t->enabled = enabled;
	return rtc_tad_program(t);
}

static const struct rtc_class_ops rtc_tad_ops = {
	.read_time = rtc_tad_read_time,
	.read_alarm = rtc_tad_read_alarm,
	.set_alarm = rtc_tad_set_alarm,
	.alarm_irq_enable = rtc_tad_alarm_irq_enable,
};

/*
 * Debug view of both timers: "ac <seconds left|idle> dc <...> status <ac> <dc>",
 * where status is the ACPI _GWS word (bit 0 expired, bit 1 woke the system).
 */
static ssize_t timers_show(struct device *dev, struct device_attribute *attr, char *buf)
{
	struct rtc_tad *t = dev_get_drvdata(dev);
	u32 left[2], gws[2], timer;
	int ret, len = 0;

	guard(mutex)(&t->lock);
	for (timer = TAD_TIMER_AC; timer <= TAD_TIMER_DC; timer++) {
		ret = rtc_tad_cmd(t, TAD_OP_TIV, timer, 0, &left[timer]);
		if (!ret)
			ret = rtc_tad_cmd(t, TAD_OP_GWS, timer, 0, &gws[timer]);
		if (ret)
			return ret;
	}
	for (timer = TAD_TIMER_AC; timer <= TAD_TIMER_DC; timer++) {
		if (left[timer] == TAD_DISABLED)
			len += sysfs_emit_at(buf, len, "%s idle ", timer ? "dc" : "ac");
		else
			len += sysfs_emit_at(buf, len, "%s %u ", timer ? "dc" : "ac", left[timer]);
	}
	len += sysfs_emit_at(buf, len, "status %#x %#x\n", gws[0], gws[1]);
	return len;
}
static DEVICE_ATTR_RO(timers);

static struct attribute *rtc_tad_attrs[] = {
	&dev_attr_timers.attr,
	NULL
};
ATTRIBUTE_GROUPS(rtc_tad);

static int rtc_tad_probe(struct auxiliary_device *adev, const struct auxiliary_device_id *id)
{
	struct device *dev = &adev->dev;
	struct rtc_tad *t;
	int ret;

	/* the pmic_glink client takes pmic_glink's driver data: wait for its probe */
	if (!dev_get_drvdata(dev->parent))
		return -EPROBE_DEFER;

	t = devm_kzalloc(dev, sizeof(*t), GFP_KERNEL);
	if (!t)
		return -ENOMEM;
	t->dev = dev;
	t->state = SERVREG_SERVICE_STATE_DOWN;
	mutex_init(&t->lock);
	init_completion(&t->done);
	dev_set_drvdata(dev, t);

	t->client = devm_pmic_glink_client_alloc(dev, TAD_OWNER, rtc_tad_cb, rtc_tad_pdr, t);
	if (IS_ERR(t->client))
		return PTR_ERR(t->client);

	t->rtc = devm_rtc_allocate_device(dev);
	if (IS_ERR(t->rtc))
		return PTR_ERR(t->rtc);
	t->rtc->ops = &rtc_tad_ops;
	t->rtc->range_min = 0;
	t->rtc->range_max = U32_MAX;
	clear_bit(RTC_FEATURE_UPDATE_INTERRUPT, t->rtc->features);
	set_bit(RTC_FEATURE_ALARM_WAKEUP_ONLY, t->rtc->features);

	/*
	 * Wakeup-capable, but enabled only after registering: alarmtimer adopts
	 * the first RTC that may wake the system when it is registered, and that
	 * has to stay rtc-cntp (this alarm cannot wake s2idle). rtcwake needs the
	 * wakeup enabled.
	 */
	device_set_wakeup_capable(dev, true);
	ret = devm_rtc_register_device(t->rtc);
	if (ret)
		return ret;
	device_wakeup_enable(dev);

	pmic_glink_client_register(t->client);
	dev_info(dev, "power-on alarm (ADSP time-and-alarm timers) as %s\n",
		 dev_name(&t->rtc->dev));
	return 0;
}

static void rtc_tad_remove(struct auxiliary_device *adev)
{
	device_wakeup_disable(&adev->dev);
}

static const struct auxiliary_device_id rtc_tad_ids[] = {
	{ .name = KBUILD_MODNAME ".tad" },
	{}
};
MODULE_DEVICE_TABLE(auxiliary, rtc_tad_ids);

static struct auxiliary_driver rtc_tad_driver = {
	.name = "tad",
	.probe = rtc_tad_probe,
	.remove = rtc_tad_remove,
	.id_table = rtc_tad_ids,
	.driver.dev_groups = rtc_tad_groups,
};

static void rtc_tad_adev_release(struct device *dev)
{
	kfree(to_auxiliary_dev(dev));
}

/*
 * pmic_glink creates auxiliary devices only for its own clients, so add one
 * under the pmic-glink device (a pmic_glink client finds its pmic_glink
 * through the parent).
 */
static int __init rtc_tad_init(void)
{
	struct device *pg;
	int ret;

	pg = bus_find_device_by_name(&platform_bus_type, NULL, "pmic-glink");
	if (!pg)
		return -ENODEV;

	tad_adev = kzalloc(sizeof(*tad_adev), GFP_KERNEL);
	if (!tad_adev) {
		put_device(pg);
		return -ENOMEM;
	}
	tad_adev->name = "tad";
	tad_adev->id = 0;
	tad_adev->dev.parent = pg;
	tad_adev->dev.release = rtc_tad_adev_release;
	put_device(pg);

	ret = auxiliary_device_init(tad_adev);
	if (ret) {
		kfree(tad_adev);
		return ret;
	}
	ret = auxiliary_device_add(tad_adev);
	if (ret) {
		auxiliary_device_uninit(tad_adev);
		return ret;
	}
	ret = auxiliary_driver_register(&rtc_tad_driver);
	if (ret) {
		auxiliary_device_delete(tad_adev);
		auxiliary_device_uninit(tad_adev);
	}
	return ret;
}

static void __exit rtc_tad_exit(void)
{
	auxiliary_driver_unregister(&rtc_tad_driver);
	auxiliary_device_delete(tad_adev);
	auxiliary_device_uninit(tad_adev);
}

module_init(rtc_tad_init);
module_exit(rtc_tad_exit);
/* after the PMIC RTC (rtc0) and rtc-cntp (alarmtimer's RTC); pmic_glink for the channel */
MODULE_SOFTDEP("pre: rtc_pm8xxx rtc_cntp pmic_glink");
MODULE_DESCRIPTION("RTC power-on alarm on the ADSP time-and-alarm timers (pmic_glink)");
MODULE_LICENSE("GPL");
