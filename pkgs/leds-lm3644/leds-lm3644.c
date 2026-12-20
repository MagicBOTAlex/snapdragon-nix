// SPDX-License-Identifier: GPL-2.0-only
/*
 * TI LM3644 dual-output flash/torch LED driver, torch mode only.
 *
 * On the Acer Aspire 14 AI the LM3644 (CCI0 bus 0, 0x63) drives the IR
 * illuminator next to the HM1092 face-authentication sensor. Both outputs light
 * the same emitter. The chip sits on the IR camera module's rails, so it only
 * answers while they are on: the driver enables its supplies whenever the LED
 * is lit and drops them again when it goes dark. Every power-up resets the
 * chip, so each turn-on writes the full configuration.
 *
 * Torch current per output: 0.977 mA + code * 1.4 mA (code 0..127). LED class
 * brightness b (1..max) maps to code b - 1; max follows led-max-microamp.
 */

#include <linux/bits.h>
#include <linux/delay.h>
#include <linux/i2c.h>
#include <linux/leds.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/property.h>
#include <linux/regulator/consumer.h>

#define LM3644_REG_ENABLE		0x01
#define LM3644_ENABLE_LED1		BIT(0)
#define LM3644_ENABLE_LED2		BIT(1)
#define LM3644_MODE_STANDBY		(0 << 2)
#define LM3644_MODE_TORCH		(2 << 2)
#define LM3644_ENABLE_TX		BIT(7)	/* power-on default, kept */
#define LM3644_REG_LED1_TORCH		0x05
#define LM3644_REG_LED2_TORCH		0x06
#define LM3644_TORCH_LED2_OVERRIDE	BIT(7)	/* in 0x05: LED2 current = LED1 */
#define LM3644_REG_FLAGS1		0x0a
#define LM3644_REG_FLAGS2		0x0b
#define LM3644_REG_DEVICE_ID		0x0c
#define LM3644_DEVICE_ID		0x02

#define LM3644_TORCH_MIN_UA		977
#define LM3644_TORCH_STEP_UA		1400
#define LM3644_TORCH_CODES		128
#define LM3644_DEFAULT_MAX_UA		50000
#define LM3644_POWER_UP_US		2000

static const char * const lm3644_supply_names[] = { "vin", "vio" };

struct lm3644 {
	struct i2c_client *client;
	struct led_classdev cdev;
	struct regulator_bulk_data supplies[ARRAY_SIZE(lm3644_supply_names)];
	struct mutex lock;	/* powered, register writes */
	u8 outputs;		/* LM3644_ENABLE_LED1/2 */
	bool powered;
};

static int lm3644_power_on(struct lm3644 *led)
{
	int ret;

	ret = regulator_bulk_enable(ARRAY_SIZE(led->supplies), led->supplies);
	if (ret)
		return ret;
	usleep_range(LM3644_POWER_UP_US, LM3644_POWER_UP_US + 500);
	return 0;
}

static void lm3644_power_off(struct lm3644 *led)
{
	regulator_bulk_disable(ARRAY_SIZE(led->supplies), led->supplies);
}

static int lm3644_write(struct lm3644 *led, u8 reg, u8 val)
{
	int ret = i2c_smbus_write_byte_data(led->client, reg, val);

	if (ret)
		dev_err(&led->client->dev, "write 0x%02x=0x%02x failed: %d\n",
			reg, val, ret);
	return ret;
}

/* Reading the flag registers clears them; log what a turn-on left behind. */
static void lm3644_check_flags(struct lm3644 *led)
{
	int f1 = i2c_smbus_read_byte_data(led->client, LM3644_REG_FLAGS1);
	int f2 = i2c_smbus_read_byte_data(led->client, LM3644_REG_FLAGS2);

	/* bit 7 of FLAGS1 is the TX-pin event, not a fault */
	if ((f1 >= 0 && (f1 & 0x7f)) || f2 > 0)
		dev_warn(&led->client->dev, "fault flags 0x%02x 0x%02x\n", f1, f2);
}

static int lm3644_brightness_set(struct led_classdev *cdev,
				 enum led_brightness brightness)
{
	struct lm3644 *led = container_of(cdev, struct lm3644, cdev);
	u8 code, torch;
	int ret;

	guard(mutex)(&led->lock);

	if (brightness == LED_OFF) {
		if (!led->powered)
			return 0;
		lm3644_write(led, LM3644_REG_ENABLE,
			     LM3644_ENABLE_TX | LM3644_MODE_STANDBY);
		lm3644_power_off(led);
		led->powered = false;
		return 0;
	}

	if (!led->powered) {
		ret = lm3644_power_on(led);
		if (ret)
			return ret;
		led->powered = true;
	}

	code = brightness - 1;
	torch = code;
	if (led->outputs == (LM3644_ENABLE_LED1 | LM3644_ENABLE_LED2))
		torch |= LM3644_TORCH_LED2_OVERRIDE;

	ret = lm3644_write(led, LM3644_REG_LED1_TORCH, torch);
	if (!ret && !(torch & LM3644_TORCH_LED2_OVERRIDE))
		ret = lm3644_write(led, LM3644_REG_LED2_TORCH, code);
	if (!ret)
		ret = lm3644_write(led, LM3644_REG_ENABLE,
				   LM3644_ENABLE_TX | LM3644_MODE_TORCH | led->outputs);
	if (ret) {
		lm3644_power_off(led);
		led->powered = false;
		return ret;
	}

	lm3644_check_flags(led);
	return 0;
}

static int lm3644_parse_child(struct lm3644 *led, struct fwnode_handle *child)
{
	struct device *dev = &led->client->dev;
	u32 sources[2], max_ua = LM3644_DEFAULT_MAX_UA;
	int n, i;

	n = fwnode_property_count_u32(child, "led-sources");
	if (n <= 0) {
		led->outputs = LM3644_ENABLE_LED1 | LM3644_ENABLE_LED2;
	} else {
		if (n > ARRAY_SIZE(sources))
			return dev_err_probe(dev, -EINVAL, "too many led-sources\n");
		fwnode_property_read_u32_array(child, "led-sources", sources, n);
		for (i = 0; i < n; i++) {
			if (sources[i] < 1 || sources[i] > 2)
				return dev_err_probe(dev, -EINVAL,
						     "led-sources must be 1 or 2\n");
			led->outputs |= BIT(sources[i] - 1);
		}
	}

	fwnode_property_read_u32(child, "led-max-microamp", &max_ua);
	if (max_ua < LM3644_TORCH_MIN_UA)
		return dev_err_probe(dev, -EINVAL, "led-max-microamp too low\n");

	led->cdev.max_brightness = min((max_ua - LM3644_TORCH_MIN_UA) /
				       LM3644_TORCH_STEP_UA + 1,
				       (u32)LM3644_TORCH_CODES);
	return 0;
}

static int lm3644_probe(struct i2c_client *client)
{
	struct device *dev = &client->dev;
	struct led_init_data init_data = {};
	struct fwnode_handle *child;
	struct lm3644 *led;
	int id, ret, i;

	led = devm_kzalloc(dev, sizeof(*led), GFP_KERNEL);
	if (!led)
		return -ENOMEM;
	led->client = client;

	ret = devm_mutex_init(dev, &led->lock);
	if (ret)
		return ret;

	for (i = 0; i < ARRAY_SIZE(lm3644_supply_names); i++)
		led->supplies[i].supply = lm3644_supply_names[i];
	ret = devm_regulator_bulk_get(dev, ARRAY_SIZE(led->supplies), led->supplies);
	if (ret)
		return dev_err_probe(dev, ret, "failed to get supplies\n");

	child = device_get_next_child_node(dev, NULL);
	if (!child)
		return dev_err_probe(dev, -EINVAL, "no LED child node\n");

	ret = lm3644_parse_child(led, child);
	if (ret)
		goto out_put;

	/* The chip only answers with its rails up. */
	ret = lm3644_power_on(led);
	if (ret) {
		dev_err_probe(dev, ret, "failed to enable supplies\n");
		goto out_put;
	}
	id = i2c_smbus_read_byte_data(client, LM3644_REG_DEVICE_ID);
	lm3644_power_off(led);
	if (id < 0) {
		ret = dev_err_probe(dev, id, "no answer at 0x%02x\n", client->addr);
		goto out_put;
	}
	if (id != LM3644_DEVICE_ID)
		dev_warn(dev, "unexpected device id 0x%02x\n", id);

	led->cdev.brightness_set_blocking = lm3644_brightness_set;
	led->cdev.flags = LED_CORE_SUSPENDRESUME;
	init_data.fwnode = child;
	init_data.devicename = "lm3644";

	ret = devm_led_classdev_register_ext(dev, &led->cdev, &init_data);
	if (ret) {
		dev_err_probe(dev, ret, "failed to register LED\n");
		goto out_put;
	}

	dev_info(dev, "LM3644 id 0x%02x, outputs 0x%x, max %u uA per output\n", id,
		 led->outputs, LM3644_TORCH_MIN_UA +
		 (led->cdev.max_brightness - 1) * LM3644_TORCH_STEP_UA);

out_put:
	fwnode_handle_put(child);
	return ret;
}

static const struct of_device_id lm3644_of_match[] = {
	{ .compatible = "ti,lm3644" },
	{ }
};
MODULE_DEVICE_TABLE(of, lm3644_of_match);

static const struct i2c_device_id lm3644_id[] = {
	{ "lm3644" },
	{ }
};
MODULE_DEVICE_TABLE(i2c, lm3644_id);

static struct i2c_driver lm3644_driver = {
	.driver = {
		.name = "leds-lm3644",
		.of_match_table = lm3644_of_match,
	},
	.probe = lm3644_probe,
	.id_table = lm3644_id,
};
module_i2c_driver(lm3644_driver);

MODULE_DESCRIPTION("TI LM3644 torch LED driver");
MODULE_LICENSE("GPL");
