// SPDX-License-Identifier: GPL-2.0-only
/*
 * Acer Aspire 14 AI / 16 AI (Snapdragon X, x1p42100) embedded controller
 *
 * The Compal/ENE EC sits at I2C address 0x70 and speaks the same EC-RAM
 * protocol as the Lenovo Yoga Slim 7x Gen 11 EC (BLOCK_WRITE 0x02 with a
 * 5-byte request, then BLOCK_READ 0x01 returning 6 bytes).
 *
 * The EC runs the fan curve, but it keys it on the SoC temperature that
 * the OS feeds into EC RAM 0xB0/0xB1 (deci-degrees Celsius, little endian).
 * The expected rate is once a second with a 10-sample moving average (ACPI \_SB.I2C6._DSM "Temp to EC"). Without the feed the EC sees
 * 0 C and never spins the fan. This driver does the feed from the SoC
 * thermal zones, exposes the fan speed and the EC thermistors via hwmon,
 * acknowledges EC events and sends the modern standby notifications. It also
 * marks the keyboard as powered (as ACPI ECKB._PS0 does), so the EC handles
 * the keyboard backlight itself: F11 levels and the idle auto-off.
 *
 * Because the EC derives the fan speed only from the fed value, a fan curve
 * can be applied in software: fan_curve maps the measured SoC temperature to
 * the fed one. A hard floor keeps the fed value at or above the measured one
 * from 80 C on, and never more than 25 C below it under that, so a curve can
 * only delay cooling at low temperatures (see acer_ec_curve_floor()).
 */

#include <linux/array_size.h>
#include <linux/bits.h>
#include <linux/cleanup.h>
#include <linux/delay.h>
#include <linux/device.h>
#include <linux/devm-helpers.h>
#include <linux/err.h>
#include <linux/hwmon.h>
#include <linux/i2c.h>
#include <linux/interrupt.h>
#include <linux/kstrtox.h>
#include <linux/lockdep.h>
#include <linux/math64.h>
#include <linux/minmax.h>
#include <linux/module.h>
#include <linux/moduleparam.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/pm.h>
#include <linux/slab.h>
#include <linux/string.h>
#include <linux/sysfs.h>
#include <linux/thermal.h>
#include <linux/types.h>
#include <linux/units.h>
#include <linux/workqueue.h>

#define ACER_EC_BLOCK_READ		0x01
#define ACER_EC_BLOCK_WRITE		0x02
#define ACER_EC_REQ_LEN			5
#define ACER_EC_RESP_LEN		6

#define ACER_EC_CMD_RAM_READ		0xb0	/* ECNR */
#define ACER_EC_CMD_RAM_WRITE		0xb1	/* ECNW */
#define ACER_EC_CMD_EVENT		0x84	/* SCI query (INTR) */
#define ACER_EC_EVT_MAX_DRAIN		8

/* EC RAM map (DSDT names in comments) */
#define ACER_EC_TRT1			0x90	/* EC thermistor 1, degrees C */
#define ACER_EC_TRT2			0x91	/* EC thermistor 2, degrees C */
#define ACER_EC_TRT_MAX			120
#define ACER_EC_F1SL			0x9a	/* fan 1 RPM, 16-bit LE */
#define ACER_EC_F2SL			0x9c	/* fan 2 RPM, 16-bit LE */
#define ACER_EC_KBTO			0x06	/* keyboard backlight idle-off, s */
#define ACER_EC_ECDR			0xa3	/* device ready flags */
#define ACER_EC_ECDR_KBD		BIT(6)	/* keyboard powered (ECKB._PS0) */
#define ACER_EC_CSST			0xa6	/* modern standby notify */
#define ACER_EC_CSST_MS_ENTER		BIT(6)
#define ACER_EC_CSST_MS_EXIT		BIT(7)
#define ACER_EC_CSST_POLL_MS		20
#define ACER_EC_CSST_TIMEOUT_MS		1000
#define ACER_EC_KBD_SETTLE_MS		2000	/* enter -> exit at probe */
#define ACER_EC_T1LB			0xb0	/* SoC Tj fed by the OS, deci-C LE */
#define ACER_EC_T1HB			0xb1

/* EC SCI events (DSDT \_SB.I2C6.INTR) */
#define ACER_EC_EVT_USB			0x20
#define ACER_EC_EVT_UCSI		0x21
#define ACER_EC_EVT_HPD			0x22
#define ACER_EC_EVT_BAT_STATUS		0x24
#define ACER_EC_EVT_BAT_INFO		0x25
#define ACER_EC_EVT_THERMAL_TRIP	0x36
#define ACER_EC_EVT_AC			0x37
#define ACER_EC_EVT_FAN1_STATUS		0x50
#define ACER_EC_EVT_FAN2_STATUS		0x51
#define ACER_EC_EVT_FAN1_SPEED		0x52
#define ACER_EC_EVT_FAN2_SPEED		0x53
#define ACER_EC_EVT_THERMAL_TRIP2	0x56

/* sampling period and moving-average length of the Tj feed */
#define ACER_EC_FEED_PERIOD_MS		1000
#define ACER_EC_FEED_SAMPLES		10
#define ACER_EC_FEED_MAX_DC		1500	/* clamp at 150.0 C */

/*
 * Fan curve safety: from ACER_EC_CURVE_SAFE_DC on the fed value is never
 * below the measured one; under it the curve may lower the fed value by at
 * most (ACER_EC_CURVE_SAFE_DC - measured), capped at ACER_EC_CURVE_MAX_DELAY_DC.
 * The floor is continuous, so there is no step at the threshold.
 */
#define ACER_EC_CURVE_SAFE_DC		800	/* 80.0 C */
#define ACER_EC_CURVE_MAX_DELAY_DC	250	/* 25.0 C */
#define ACER_EC_CURVE_MAX_POINTS	8
#define ACER_EC_CURVE_MAX_C		150

struct acer_ec_curve {
	const char *name;			/* preset name, NULL = custom */
	unsigned int num;			/* 0 = identity */
	int real[ACER_EC_CURVE_MAX_POINTS];	/* deci-C, strictly increasing */
	int fed[ACER_EC_CURVE_MAX_POINTS];	/* deci-C, non-decreasing */
};

struct acer_ec_curve_preset {
	const char *name;
	unsigned int num;
	struct { int real, fed; } pt[ACER_EC_CURVE_MAX_POINTS];	/* C */
};

/*
 * Measured on the A14 (fed -> fan 1): 38 C ~3500-3900 rpm, 50 C 5400 rpm,
 * 70 C 6900 rpm, 90 C 7500 rpm; feeding 0 C stops the fan.
 */
static const struct acer_ec_curve_preset acer_ec_curve_presets[] = {
	/* identity: the EC's own curve */
	{ .name = "default" },
	/* lower fan speed up to 70 C, identity again from 80 C */
	{ .name = "quiet", .num = 4,
	  .pt = { { 40, 30 }, { 55, 45 }, { 70, 63 }, { 80, 80 } } },
	/* fan earlier and faster, +10 C from 80 C on */
	{ .name = "cool", .num = 4,
	  .pt = { { 30, 40 }, { 50, 62 }, { 70, 82 }, { 80, 90 } } },
};

/* the active curve; global like the module parameter that sets it */
static DEFINE_MUTEX(acer_ec_curve_lock);
static struct acer_ec_curve acer_ec_curve = { .name = "default" };

static bool feed = true;
module_param(feed, bool, 0444);
MODULE_PARM_DESC(feed, "Feed the SoC temperature to the EC fan controller (default: on)");

static bool standby_notify = true;
module_param(standby_notify, bool, 0444);
MODULE_PARM_DESC(standby_notify, "Send modern standby enter/exit (EC 0xA6) on suspend/resume (default: on)");

static bool kbd_ready = true;
module_param(kbd_ready, bool, 0444);
MODULE_PARM_DESC(kbd_ready, "Tell the EC the keyboard is powered (EC 0xA3 bit 6, like ECKB._PS0) so it runs the F11 backlight levels and idle-off itself (default: on)");

static unsigned int kbd_timeout;
module_param(kbd_timeout, uint, 0444);
MODULE_PARM_DESC(kbd_timeout, "Keyboard backlight idle-off in seconds, 1-255, set at probe and resume (default: 0 = keep the EC's 30 s)");

/* the A14 EC reports a second, independently moving tach at 0x9C/0x9D */
static bool fan2 = true;
module_param(fan2, bool, 0444);
MODULE_PARM_DESC(fan2, "Expose fan 2 (EC 0x9C/0x9D) in hwmon (default: on)");

static bool debug;
module_param(debug, bool, 0644);
MODULE_PARM_DESC(debug, "Log EC events and fed temperatures at info level");

/* ---- fan curve ---- */

/* Lowest value that may be fed for a measured temperature (both deci-C). */
static int acer_ec_curve_floor(int real)
{
	return real - clamp(ACER_EC_CURVE_SAFE_DC - real, 0, ACER_EC_CURVE_MAX_DELAY_DC);
}

/*
 * Piecewise linear between the points; outside them the offset of the
 * nearest end point is kept. The result never goes below the safety floor.
 */
static int acer_ec_curve_map(const struct acer_ec_curve *c, int real)
{
	unsigned int n = c->num, i;
	int fed;

	if (!n) {
		fed = real;
	} else if (real <= c->real[0]) {
		fed = real + c->fed[0] - c->real[0];
	} else if (real >= c->real[n - 1]) {
		fed = real + c->fed[n - 1] - c->real[n - 1];
	} else {
		for (i = 1; real > c->real[i]; i++)
			;
		fed = c->fed[i - 1] + (real - c->real[i - 1]) *
		      (c->fed[i] - c->fed[i - 1]) / (c->real[i] - c->real[i - 1]);
	}

	return clamp(max(fed, acer_ec_curve_floor(real)), 0, ACER_EC_FEED_MAX_DC);
}

static void acer_ec_curve_from_preset(const struct acer_ec_curve_preset *p,
				      struct acer_ec_curve *c)
{
	unsigned int i;

	c->name = p->name;
	c->num = p->num;
	for (i = 0; i < p->num; i++) {
		c->real[i] = p->pt[i].real * 10;
		c->fed[i] = p->pt[i].fed * 10;
	}
}

/*
 * Accepts a preset name or up to 8 "measured:fed" points in whole degrees C,
 * e.g. "45:40,60:55,75:75,85:90". Measured must be strictly increasing and
 * fed non-decreasing, so a hotter SoC never gets a slower fan.
 */
static int acer_ec_curve_parse(const char *val, struct acer_ec_curve *c)
{
	char *buf __free(kfree) = kstrdup(val, GFP_KERNEL);
	char *s, *tok;
	unsigned int i;

	if (!buf)
		return -ENOMEM;
	s = strim(buf);
	memset(c, 0, sizeof(*c));

	for (i = 0; i < ARRAY_SIZE(acer_ec_curve_presets); i++) {
		if (!strcmp(s, acer_ec_curve_presets[i].name)) {
			acer_ec_curve_from_preset(&acer_ec_curve_presets[i], c);
			return 0;
		}
	}

	while ((tok = strsep(&s, ","))) {
		char *colon = strchr(tok, ':');
		int real, fed, ret;

		if (!colon || c->num == ACER_EC_CURVE_MAX_POINTS)
			return -EINVAL;
		*colon = '\0';

		ret = kstrtoint(strim(tok), 10, &real);
		if (ret)
			return ret;
		ret = kstrtoint(strim(colon + 1), 10, &fed);
		if (ret)
			return ret;
		if (real < 0 || real > ACER_EC_CURVE_MAX_C ||
		    fed < 0 || fed > ACER_EC_CURVE_MAX_C)
			return -ERANGE;

		real *= 10;
		fed *= 10;
		if (c->num && (real <= c->real[c->num - 1] || fed < c->fed[c->num - 1]))
			return -EINVAL;

		c->real[c->num] = real;
		c->fed[c->num] = fed;
		c->num++;
	}

	return c->num ? 0 : -EINVAL;
}

static int acer_ec_curve_show(char *buf)
{
	unsigned int i;
	int len = 0;

	guard(mutex)(&acer_ec_curve_lock);

	if (acer_ec_curve.name)
		return scnprintf(buf, PAGE_SIZE, "%s\n", acer_ec_curve.name);

	for (i = 0; i < acer_ec_curve.num; i++)
		len += scnprintf(buf + len, PAGE_SIZE - len, "%s%d:%d", i ? "," : "",
				 acer_ec_curve.real[i] / 10, acer_ec_curve.fed[i] / 10);
	len += scnprintf(buf + len, PAGE_SIZE - len, "\n");

	return len;
}

static int acer_ec_curve_store(const char *val)
{
	struct acer_ec_curve c;
	int ret;

	ret = acer_ec_curve_parse(val, &c);
	if (ret)
		return ret;

	scoped_guard(mutex, &acer_ec_curve_lock)
		acer_ec_curve = c;

	pr_info("acer-aspire-ai-ec: fan curve %s\n", c.name ?: "custom");
	return 0;
}

static int acer_ec_curve_param_set(const char *val, const struct kernel_param *kp)
{
	return acer_ec_curve_store(val);
}

static int acer_ec_curve_param_get(char *buf, const struct kernel_param *kp)
{
	return acer_ec_curve_show(buf);
}

static const struct kernel_param_ops acer_ec_curve_param_ops = {
	.set = acer_ec_curve_param_set,
	.get = acer_ec_curve_param_get,
};
module_param_cb(fan_curve, &acer_ec_curve_param_ops, NULL, 0644);
MODULE_PARM_DESC(fan_curve,
		 "Fan curve: default (identity), quiet, cool, or \"measured:fed,...\" in C (max 8 points); fed >= measured from 80 C on");

struct acer_ec {
	struct i2c_client *client;
	struct device *hwmon;
	/* serializes all EC transactions */
	struct mutex lock;

	/* temperature feed */
	struct delayed_work feed_work;
	const char **tz_names;
	struct thermal_zone_device **tz;
	unsigned int num_tz;
	int samples[ACER_EC_FEED_SAMPLES];	/* millidegrees C */
	unsigned int num_samples;
	unsigned int next_sample;
	int fed_dc;				/* last value written, deci-C */
	int real_dc;				/* averaged SoC temperature, deci-C */
	bool feeding;
	unsigned int ticks;

	/* keyboard backlight bring-up, second half */
	struct delayed_work kbd_work;
};

static int acer_ec_command(struct acer_ec *ec, u8 cmd, u8 arg0, u8 arg1,
			   u8 resp[ACER_EC_RESP_LEN])
{
	u8 req[ACER_EC_REQ_LEN] = { cmd, arg0, arg1 };
	int ret;

	lockdep_assert_held(&ec->lock);

	ret = i2c_smbus_write_i2c_block_data(ec->client, ACER_EC_BLOCK_WRITE,
					     sizeof(req), req);
	if (ret < 0)
		return ret;

	usleep_range(2000, 3000);

	ret = i2c_smbus_read_i2c_block_data(ec->client, ACER_EC_BLOCK_READ,
					    ACER_EC_RESP_LEN, resp);
	if (ret < 0)
		return ret;
	if (ret != ACER_EC_RESP_LEN)
		return -EIO;

	return 0;
}

static int acer_ec_ram_read(struct acer_ec *ec, u8 addr, u8 *val)
{
	u8 resp[ACER_EC_RESP_LEN];
	int ret;

	ret = acer_ec_command(ec, ACER_EC_CMD_RAM_READ, addr, 0, resp);
	if (ret)
		return ret;

	*val = resp[0];
	return 0;
}

/*
 * ECNW in the DSDT is a single 5-byte I2CW write; the EC does not return
 * anything meaningful for it, so do not issue a BLOCK_READ afterwards.
 */
static int acer_ec_ram_write(struct acer_ec *ec, u8 addr, u8 val)
{
	u8 req[ACER_EC_REQ_LEN] = { ACER_EC_CMD_RAM_WRITE, addr, val };
	int ret;

	lockdep_assert_held(&ec->lock);

	ret = i2c_smbus_write_i2c_block_data(ec->client, ACER_EC_BLOCK_WRITE,
					     sizeof(req), req);
	return ret < 0 ? ret : 0;
}

static int acer_ec_ram_read16(struct acer_ec *ec, u8 addr, u16 *val)
{
	u8 lo, hi;
	int ret;

	ret = acer_ec_ram_read(ec, addr, &lo);
	if (ret)
		return ret;
	ret = acer_ec_ram_read(ec, addr + 1, &hi);
	if (ret)
		return ret;

	*val = (hi << 8) | lo;
	return 0;
}

static int acer_ec_write_tj(struct acer_ec *ec, int dc)
{
	int ret;

	ret = acer_ec_ram_write(ec, ACER_EC_T1LB, dc & 0xff);
	if (ret)
		return ret;

	return acer_ec_ram_write(ec, ACER_EC_T1HB, (dc >> 8) & 0xff);
}

/* ---- SoC temperature feed ---- */

/*
 * The EC expects the "SoC Tj" value, the hottest on-die sensor. Use the
 * maximum of every CPU and GPU tsens zone in the DT (cpuN-M-{top,btm},
 * cpussN-{top,btm}, gpuss-N). The zones register when the tsens driver
 * probes, which may be after us, so they are looked up lazily by name.
 */
static bool acer_ec_tz_wanted(const char *name)
{
	return str_has_prefix(name, "cpu") || str_has_prefix(name, "gpuss");
}

static int acer_ec_find_zones(struct acer_ec *ec)
{
	struct device *dev = &ec->client->dev;
	struct device_node *zones __free(device_node) =
		of_find_node_by_path("/thermal-zones");
	unsigned int n = 0;

	if (!zones)
		return -ENODEV;

	for_each_available_child_of_node_scoped(zones, child)
		if (acer_ec_tz_wanted(child->name))
			n++;
	if (!n)
		return -ENODEV;

	ec->tz_names = devm_kcalloc(dev, n, sizeof(*ec->tz_names), GFP_KERNEL);
	ec->tz = devm_kcalloc(dev, n, sizeof(*ec->tz), GFP_KERNEL);
	if (!ec->tz_names || !ec->tz)
		return -ENOMEM;

	for_each_available_child_of_node_scoped(zones, child) {
		if (!acer_ec_tz_wanted(child->name))
			continue;
		if (ec->num_tz == n)
			break;
		ec->tz_names[ec->num_tz] = devm_kstrdup(dev, child->name, GFP_KERNEL);
		if (!ec->tz_names[ec->num_tz])
			return -ENOMEM;
		ec->num_tz++;
	}

	return 0;
}

static int acer_ec_soc_temp(struct acer_ec *ec, int *max_mc)
{
	bool found = false;
	unsigned int i;
	int t;

	for (i = 0; i < ec->num_tz; i++) {
		if (IS_ERR_OR_NULL(ec->tz[i])) {
			ec->tz[i] = thermal_zone_get_zone_by_name(ec->tz_names[i]);
			if (IS_ERR(ec->tz[i]))
				continue;
		}

		if (thermal_zone_get_temp(ec->tz[i], &t))
			continue;

		if (!found || t > *max_mc)
			*max_mc = t;
		found = true;
	}

	return found ? 0 : -ENODATA;
}

static void acer_ec_feed_work(struct work_struct *work)
{
	struct acer_ec *ec = container_of(work, struct acer_ec, feed_work.work);
	struct device *dev = &ec->client->dev;
	long long sum = 0;
	unsigned int i;
	int t, real, dc, ret;

	ret = acer_ec_soc_temp(ec, &t);
	if (ret) {
		dev_warn_ratelimited(dev, "no SoC thermal zone readable yet\n");
		goto resched;
	}

	ec->samples[ec->next_sample] = t;
	ec->next_sample = (ec->next_sample + 1) % ACER_EC_FEED_SAMPLES;
	if (ec->num_samples < ACER_EC_FEED_SAMPLES)
		ec->num_samples++;

	for (i = 0; i < ec->num_samples; i++)
		sum += ec->samples[i];
	real = clamp_t(int, div_s64(sum, ec->num_samples) / 100, 0, ACER_EC_FEED_MAX_DC);
	scoped_guard(mutex, &acer_ec_curve_lock)
		dc = acer_ec_curve_map(&acer_ec_curve, real);

	scoped_guard(mutex, &ec->lock) {
		if (!ec->feeding)
			return;
		ret = acer_ec_write_tj(ec, dc);
		if (!ret)
			ec->fed_dc = dc;
		ec->real_dc = real;
	}

	if (ret)
		dev_err_ratelimited(dev, "failed to feed the SoC temperature: %d\n", ret);
	else if (debug && !(ec->ticks++ % 10))
		dev_info(dev, "fed SoC Tj %d.%d C for %d.%d C (max zone now %d mC)\n",
			 dc / 10, dc % 10, real / 10, real % 10, t);

resched:
	schedule_delayed_work(&ec->feed_work, msecs_to_jiffies(ACER_EC_FEED_PERIOD_MS));
}

static void acer_ec_feed_start(struct acer_ec *ec)
{
	scoped_guard(mutex, &ec->lock)
		ec->feeding = true;
	ec->num_samples = 0;
	ec->next_sample = 0;
	/* like qcpep (ActiveCoolingSendFirstSample=1): first sample right away */
	schedule_delayed_work(&ec->feed_work, 0);
}

/* Stop feeding and hand the EC a 0 C reading, the state before we loaded. */
static void acer_ec_feed_stop(struct acer_ec *ec)
{
	int ret;

	scoped_guard(mutex, &ec->lock)
		ec->feeding = false;
	cancel_delayed_work_sync(&ec->feed_work);

	guard(mutex)(&ec->lock);
	ret = acer_ec_write_tj(ec, 0);
	if (ret)
		dev_warn(&ec->client->dev, "failed to clear the SoC temperature: %d\n", ret);
	ec->fed_dc = 0;
}

static void acer_ec_feed_stop_action(void *data)
{
	struct acer_ec *ec = data;

	if (ec->feeding)
		acer_ec_feed_stop(ec);
}

/* ---- hwmon ---- */

enum { ACER_EC_TEMP_TRT1, ACER_EC_TEMP_TRT2, ACER_EC_TEMP_SOC, ACER_EC_TEMP_SOC_REAL };

static const char * const acer_ec_temp_labels[] = {
	[ACER_EC_TEMP_TRT1] = "EC thermistor 1",
	[ACER_EC_TEMP_TRT2] = "EC thermistor 2",
	[ACER_EC_TEMP_SOC] = "SoC (fed to EC)",
	[ACER_EC_TEMP_SOC_REAL] = "SoC (measured)",
};

static const char * const acer_ec_fan_labels[] = { "Fan 1", "Fan 2" };

static umode_t acer_ec_is_visible(const void *drvdata, enum hwmon_sensor_types type,
				  u32 attr, int channel)
{
	const struct acer_ec *ec = drvdata;

	switch (type) {
	case hwmon_temp:
		if (channel >= ACER_EC_TEMP_SOC && !ec->num_tz)
			return 0;
		return 0444;
	case hwmon_fan:
		if (channel == 1 && !fan2)
			return 0;
		return 0444;
	default:
		return 0;
	}
}

static int acer_ec_hwmon_read(struct device *dev, enum hwmon_sensor_types type,
			      u32 attr, int channel, long *val)
{
	struct acer_ec *ec = dev_get_drvdata(dev);
	u16 rpm;
	u8 raw;
	int ret;

	guard(mutex)(&ec->lock);

	switch (type) {
	case hwmon_temp:
		if (channel == ACER_EC_TEMP_SOC) {
			*val = ec->fed_dc * 100;
			return 0;
		}
		if (channel == ACER_EC_TEMP_SOC_REAL) {
			*val = ec->real_dc * 100;
			return 0;
		}
		ret = acer_ec_ram_read(ec, ACER_EC_TRT1 + channel, &raw);
		if (ret)
			return ret;
		if (!raw)
			return -ENODATA;
		if (raw > ACER_EC_TRT_MAX)
			return -EIO;
		*val = raw * MILLIDEGREE_PER_DEGREE;
		return 0;
	case hwmon_fan:
		ret = acer_ec_ram_read16(ec, channel ? ACER_EC_F2SL : ACER_EC_F1SL, &rpm);
		if (ret)
			return ret;
		*val = rpm;
		return 0;
	default:
		return -EOPNOTSUPP;
	}
}

static int acer_ec_hwmon_read_string(struct device *dev, enum hwmon_sensor_types type,
				     u32 attr, int channel, const char **str)
{
	switch (type) {
	case hwmon_temp:
		*str = acer_ec_temp_labels[channel];
		return 0;
	case hwmon_fan:
		*str = acer_ec_fan_labels[channel];
		return 0;
	default:
		return -EOPNOTSUPP;
	}
}

static const struct hwmon_ops acer_ec_hwmon_ops = {
	.is_visible = acer_ec_is_visible,
	.read = acer_ec_hwmon_read,
	.read_string = acer_ec_hwmon_read_string,
};

static const struct hwmon_channel_info * const acer_ec_hwmon_info[] = {
	HWMON_CHANNEL_INFO(temp,
			   HWMON_T_INPUT | HWMON_T_LABEL,
			   HWMON_T_INPUT | HWMON_T_LABEL,
			   HWMON_T_INPUT | HWMON_T_LABEL,
			   HWMON_T_INPUT | HWMON_T_LABEL),
	HWMON_CHANNEL_INFO(fan,
			   HWMON_F_INPUT | HWMON_F_LABEL,
			   HWMON_F_INPUT | HWMON_F_LABEL),
	NULL
};

static const struct hwmon_chip_info acer_ec_chip_info = {
	.ops = &acer_ec_hwmon_ops,
	.info = acer_ec_hwmon_info,
};

/* the same knob as the fan_curve module parameter, next to temp3/temp4 */
static ssize_t fan_curve_show(struct device *dev, struct device_attribute *attr,
			      char *buf)
{
	return acer_ec_curve_show(buf);
}

static ssize_t fan_curve_store(struct device *dev, struct device_attribute *attr,
			       const char *buf, size_t count)
{
	int ret = acer_ec_curve_store(buf);

	return ret ?: count;
}
static DEVICE_ATTR_RW(fan_curve);

static struct attribute *acer_ec_attrs[] = {
	&dev_attr_fan_curve.attr,
	NULL
};
ATTRIBUTE_GROUPS(acer_ec);

/* ---- events ---- */

static const char *acer_ec_event_name(u8 evt)
{
	switch (evt) {
	case ACER_EC_EVT_USB:		return "USB";
	case ACER_EC_EVT_UCSI:		return "UCSI";
	case ACER_EC_EVT_HPD:		return "DP HPD";
	case ACER_EC_EVT_BAT_STATUS:	return "battery status";
	case ACER_EC_EVT_BAT_INFO:	return "battery info";
	case ACER_EC_EVT_THERMAL_TRIP:
	case ACER_EC_EVT_THERMAL_TRIP2:	return "thermal trip change";
	case ACER_EC_EVT_AC:		return "AC adapter";
	case ACER_EC_EVT_FAN1_STATUS:	return "fan 1 status";
	case ACER_EC_EVT_FAN2_STATUS:	return "fan 2 status";
	case ACER_EC_EVT_FAN1_SPEED:	return "fan 1 speed";
	case ACER_EC_EVT_FAN2_SPEED:	return "fan 2 speed";
	default:			return NULL;
	}
}

/* Read and acknowledge queued events. Called with ec->lock held. */
static void acer_ec_drain_events(struct acer_ec *ec, bool report)
{
	struct device *dev = &ec->client->dev;
	unsigned int i;

	lockdep_assert_held(&ec->lock);

	for (i = 0; i < ACER_EC_EVT_MAX_DRAIN; i++) {
		u8 resp[ACER_EC_RESP_LEN];
		const char *name;
		u8 evt;

		if (acer_ec_command(ec, ACER_EC_CMD_EVENT, 0, 0, resp))
			break;
		evt = resp[0];
		if (!evt)
			break;

		name = acer_ec_event_name(evt);
		if (debug)
			dev_info(dev, "event %#04x (%s)\n", evt, name ?: "unknown");
		else
			dev_dbg(dev, "event %#04x (%s)\n", evt, name ?: "unknown");

		if (!report || !ec->hwmon)
			continue;

		switch (evt) {
		case ACER_EC_EVT_FAN1_STATUS:
		case ACER_EC_EVT_FAN1_SPEED:
			hwmon_notify_event(ec->hwmon, hwmon_fan, hwmon_fan_input, 0);
			break;
		case ACER_EC_EVT_FAN2_STATUS:
		case ACER_EC_EVT_FAN2_SPEED:
			if (fan2)
				hwmon_notify_event(ec->hwmon, hwmon_fan, hwmon_fan_input, 1);
			break;
		case ACER_EC_EVT_THERMAL_TRIP:
		case ACER_EC_EVT_THERMAL_TRIP2:
			hwmon_notify_event(ec->hwmon, hwmon_temp, hwmon_temp_input,
					   ACER_EC_TEMP_TRT1);
			break;
		default:
			/* USB/UCSI/HPD/battery/AC are handled by pmic_glink */
			break;
		}
	}
}

static irqreturn_t acer_ec_irq(int irq, void *data)
{
	struct acer_ec *ec = data;

	guard(mutex)(&ec->lock);
	acer_ec_drain_events(ec, true);

	return IRQ_HANDLED;
}

/* ---- modern standby ---- */

/* DSDT \_SB.I2C6._DSM(5792aa21-...) func 2: read CSST, OR in the bit, write back */
static int acer_ec_standby_notify(struct acer_ec *ec, u8 bit)
{
	u8 val;
	int ret;

	guard(mutex)(&ec->lock);

	ret = acer_ec_ram_read(ec, ACER_EC_CSST, &val);
	if (ret)
		return ret;

	return acer_ec_ram_write(ec, ACER_EC_CSST, val | bit);
}

/* ---- keyboard backlight ---- */

/*
 * The EC drives the keyboard backlight itself (EC RAM 0x31 levels 0/1/2 on
 * the F11 hotkey, 30 s idle-off, wake on typing), but only after it has
 * brought up its keyboard-light state. That bring-up needs EC RAM 0xA3
 * bit 6, which Windows sets in \_SB.ECKB._PS0 (read, OR 0x40, write; the
 * EC owns bit 7), and it runs on a modern standby transition. Without it
 * the EC only forces the light fully on and ignores the level.
 */
static int acer_ec_kbd_mark_ready(struct acer_ec *ec)
{
	u8 val;
	int ret;

	guard(mutex)(&ec->lock);

	/* the EC re-reads the timeout each time its idle timer restarts */
	if (kbd_timeout) {
		ret = acer_ec_ram_write(ec, ACER_EC_KBTO, min(kbd_timeout, 255U));
		if (ret)
			return ret;
	}

	ret = acer_ec_ram_read(ec, ACER_EC_ECDR, &val);
	if (ret)
		return ret;
	if (val & ACER_EC_ECDR_KBD)
		return 0;

	return acer_ec_ram_write(ec, ACER_EC_ECDR, val | ACER_EC_ECDR_KBD);
}

/*
 * Second half of the probe-time standby pair. The EC keeps the enter bit
 * until it handles the exit edge, then clears both bits at once.
 */
static void acer_ec_kbd_work(struct work_struct *work)
{
	struct acer_ec *ec = container_of(to_delayed_work(work), struct acer_ec,
					  kbd_work);
	struct device *dev = &ec->client->dev;
	unsigned int waited;
	u8 val = 0;
	int ret;

	ret = acer_ec_standby_notify(ec, ACER_EC_CSST_MS_EXIT);
	if (ret)
		goto err;

	for (waited = 0; waited < ACER_EC_CSST_TIMEOUT_MS; waited += ACER_EC_CSST_POLL_MS) {
		msleep(ACER_EC_CSST_POLL_MS);
		scoped_guard(mutex, &ec->lock)
			ret = acer_ec_ram_read(ec, ACER_EC_CSST, &val);
		if (ret)
			goto err;
		if (!(val & (ACER_EC_CSST_MS_ENTER | ACER_EC_CSST_MS_EXIT))) {
			dev_info(dev, "keyboard backlight handed to the EC\n");
			return;
		}
	}
	ret = -ETIMEDOUT;
err:
	dev_warn(dev, "keyboard backlight bring-up failed: %d\n", ret);
}

/* Never leave the EC in standby: run a pending exit now (unbind, suspend). */
static void acer_ec_kbd_flush(void *data)
{
	struct acer_ec *ec = data;

	flush_delayed_work(&ec->kbd_work);
}

/* Probe: set the flag and send the enter edge; the work sends the exit. */
static int acer_ec_kbd_start(struct acer_ec *ec)
{
	int ret;

	ret = acer_ec_kbd_mark_ready(ec);
	if (ret)
		return ret;

	ret = acer_ec_standby_notify(ec, ACER_EC_CSST_MS_ENTER);
	if (ret)
		return ret;

	schedule_delayed_work(&ec->kbd_work, msecs_to_jiffies(ACER_EC_KBD_SETTLE_MS));
	return 0;
}

/* ---- probe / pm ---- */

static int acer_ec_probe(struct i2c_client *client)
{
	struct device *dev = &client->dev;
	struct acer_ec *ec;
	u8 raw;
	int ret;

	if (!i2c_check_functionality(client->adapter, I2C_FUNC_SMBUS_I2C_BLOCK))
		return dev_err_probe(dev, -ENODEV, "adapter lacks SMBus block transfers\n");

	ec = devm_kzalloc(dev, sizeof(*ec), GFP_KERNEL);
	if (!ec)
		return -ENOMEM;

	ec->client = client;
	i2c_set_clientdata(client, ec);

	ret = devm_mutex_init(dev, &ec->lock);
	if (ret)
		return ret;

	/* Make sure the EC answers before registering anything. */
	scoped_guard(mutex, &ec->lock) {
		ret = acer_ec_ram_read(ec, ACER_EC_TRT1, &raw);
		if (ret)
			return dev_err_probe(dev, ret, "EC does not respond\n");
	}
	dev_dbg(dev, "EC thermistor 1: %u C\n", raw);

	if (kbd_ready) {
		ret = devm_delayed_work_autocancel(dev, &ec->kbd_work, acer_ec_kbd_work);
		if (ret)
			return ret;

		/* runs before the autocancel action */
		ret = devm_add_action_or_reset(dev, acer_ec_kbd_flush, ec);
		if (ret)
			return ret;

		ret = acer_ec_kbd_start(ec);
		if (ret)
			dev_warn(dev, "keyboard backlight bring-up failed: %d\n", ret);
	}

	if (feed) {
		ret = acer_ec_find_zones(ec);
		if (ret == -ENOMEM)
			return ret;
		if (ret)
			dev_warn(dev, "no CPU/GPU thermal zones in the DT, not feeding the EC\n");
	}

	ec->hwmon = devm_hwmon_device_register_with_info(dev, "acer_aspire_ec", ec,
							 &acer_ec_chip_info, acer_ec_groups);
	if (IS_ERR(ec->hwmon))
		return dev_err_probe(dev, PTR_ERR(ec->hwmon), "cannot register hwmon\n");

	if (ec->num_tz) {
		ret = devm_delayed_work_autocancel(dev, &ec->feed_work, acer_ec_feed_work);
		if (ret)
			return ret;

		/* runs before the autocancel action: stop, then write 0 */
		ret = devm_add_action_or_reset(dev, acer_ec_feed_stop_action, ec);
		if (ret)
			return ret;

		acer_ec_feed_start(ec);
		dev_info(dev, "feeding SoC temperature (max of %u zones) to the EC\n",
			 ec->num_tz);
	}

	if (client->irq) {
		ret = devm_request_threaded_irq(dev, client->irq, NULL, acer_ec_irq,
						IRQF_ONESHOT, "acer-aspire-ai-ec", ec);
		if (ret)
			return dev_err_probe(dev, ret, "cannot request the EC interrupt\n");

		/* flush anything queued before we were listening */
		scoped_guard(mutex, &ec->lock)
			acer_ec_drain_events(ec, false);
	}

	return 0;
}

static void acer_ec_shutdown(struct i2c_client *client)
{
	struct acer_ec *ec = i2c_get_clientdata(client);

	if (ec->feeding)
		acer_ec_feed_stop(ec);
}

static int acer_ec_suspend(struct device *dev)
{
	struct acer_ec *ec = dev_get_drvdata(dev);
	int ret;

	if (kbd_ready)
		acer_ec_kbd_flush(ec);

	/*
	 * No sampling while the SoC is in modern standby; leaving
	 * the last (possibly hot) value in place could keep the fan running
	 * through suspend, so hand the EC 0 C like at unload.
	 */
	if (ec->feeding)
		acer_ec_feed_stop(ec);

	if (standby_notify) {
		ret = acer_ec_standby_notify(ec, ACER_EC_CSST_MS_ENTER);
		if (ret)
			dev_warn(dev, "modern standby enter notify failed: %d\n", ret);
	}

	return 0;
}

static int acer_ec_resume(struct device *dev)
{
	struct acer_ec *ec = dev_get_drvdata(dev);
	int ret;

	/* like ECKB._PS0 on every keyboard D0, before the exit edge */
	if (kbd_ready) {
		ret = acer_ec_kbd_mark_ready(ec);
		if (ret)
			dev_warn(dev, "keyboard ready flag failed: %d\n", ret);
	}

	if (standby_notify) {
		ret = acer_ec_standby_notify(ec, ACER_EC_CSST_MS_EXIT);
		if (ret)
			dev_warn(dev, "modern standby exit notify failed: %d\n", ret);
	}

	if (ec->num_tz)
		acer_ec_feed_start(ec);

	return 0;
}

static DEFINE_SIMPLE_DEV_PM_OPS(acer_ec_pm_ops, acer_ec_suspend, acer_ec_resume);

static const struct of_device_id acer_ec_of_match[] = {
	{ .compatible = "acer,aspire-14-ai-ec" },
	{ }
};
MODULE_DEVICE_TABLE(of, acer_ec_of_match);

static const struct i2c_device_id acer_ec_i2c_id[] = {
	{ "acer-aspire-ai-ec" },
	{ }
};
MODULE_DEVICE_TABLE(i2c, acer_ec_i2c_id);

static struct i2c_driver acer_ec_driver = {
	.driver = {
		.name = "acer-aspire-ai-ec",
		.of_match_table = acer_ec_of_match,
		.pm = pm_sleep_ptr(&acer_ec_pm_ops),
	},
	.probe = acer_ec_probe,
	.shutdown = acer_ec_shutdown,
	.id_table = acer_ec_i2c_id,
};
module_i2c_driver(acer_ec_driver);

MODULE_DESCRIPTION("Acer Aspire 14/16 AI (Snapdragon X) embedded controller");
MODULE_LICENSE("GPL");
