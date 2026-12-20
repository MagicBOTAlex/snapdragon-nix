// SPDX-License-Identifier: GPL-2.0-only
/*
 * Acer Aspire 14 AI / 16 AI (Snapdragon X): EC keyboard extras
 *
 * The Compal EC exposes the internal keyboard as HID-over-I2C 1025:174B at
 * 0-003a. Besides the keyboard (report 7), consumer keys (report 9) and the
 * airplane button (report 0x0F), its descriptor has:
 *
 *  - report 0x0F output, Generic Desktop 0xC7 "Wireless Radio LED" (bit 0);
 *  - a vendor collection FF01:0080, report 8: input FF01:00A9 (1 bit) and
 *    output LED-page usage 0x57 (1 bit) = the mic-mute LED.
 *
 * Report 8: the raw input `08 08` means "toggle the default capture
 * endpoint mute", and the LED follows output report {8, 0|1}.
 * The EC sets bit 3 (0x08), not bit 0 as the descriptor declares, so the
 * parsed usage never changes. This driver matches the raw bytes and sends a
 * KEY_MICMUTE press + release on the vendor collection's input device.
 *
 * LEDs: platform::micmute (output report 8, default trigger audio-micmute)
 * and platform::airplane (output report 0x0F, default trigger rfkill-none,
 * i.e. lit while every radio is blocked = airplane mode).
 *
 * The EC's second HID interface at 2-0071 has the same VID:PID and no report
 * 8 output in FF01:0080; it is driven like hid-generic, plus one vendor report:
 * `04 78 ff` / `04 79 ff` is the EC's touchpad-off / touchpad-on notification
 * from its F10 hotkey. Once the keyboard is marked powered (EC RAM 0xA3 bit 6,
 * acer-aspire-ai-ec kbd_ready) the EC leaves the toggle to the host, so this
 * becomes KEY_TOUCHPAD_OFF / KEY_TOUCHPAD_ON on an "Acer EC hotkeys" device.
 */

#include <linux/hid.h>
#include <linux/input.h>
#include <linux/leds.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/slab.h>
#include <linux/types.h>

#define USB_VENDOR_ID_ACER		0x1025
#define ACER_ASPIRE_AI_EC_KBD		0x174b

#define AAK_APP_VENDOR			0xff010080	/* FF01:0080 */
#define AAK_USAGE_MICKEY		0xff0100a9	/* FF01:00A9 */
#define AAK_APP_RADIO			0x0001000c	/* GD Wireless Radio Ctls */

#define AAK_RID_MIC			0x08
#define AAK_RID_RADIO			0x0f
#define AAK_MICKEY_PRESS		0x08	/* raw byte 1 of `08 08` */

#define AAK_RID_EC_HOTKEY		0x04	/* 2-0071: `04 <code> ff` */
#define AAK_HOTKEY_TOUCHPAD_OFF		0x78
#define AAK_HOTKEY_TOUCHPAD_ON		0x79

struct aak_led {
	struct led_classdev cdev;
	struct hid_device *hdev;
	u8 report_id;
	u8 state;
};

struct aak_data {
	struct hid_device *hdev;
	struct input_dev *mic_input;	/* input dev of the FF01:0080 app */
	struct input_dev *hotkeys;	/* 2-0071: EC hotkey notifications */
	struct mutex lock;		/* serialises buf and output reports */
	u8 *buf;			/* 2-byte DMA-safe output buffer */
	struct aak_led mic;
	struct aak_led radio;
	bool leds;
};

static bool aak_has_output(struct hid_device *hdev, unsigned int id,
			   unsigned int application)
{
	struct hid_report *r =
		hdev->report_enum[HID_OUTPUT_REPORT].report_id_hash[id];

	return r && r->application == application && r->size >= 1;
}

static int aak_send(struct aak_data *d, u8 id, u8 val)
{
	int ret;

	guard(mutex)(&d->lock);
	d->buf[0] = id;
	d->buf[1] = val;
	/* SET_REPORT(Output) */
	ret = hid_hw_raw_request(d->hdev, id, d->buf, 2, HID_OUTPUT_REPORT,
				 HID_REQ_SET_REPORT);
	if (ret < 0) {
		/* Fall back to the i2c-hid output register. */
		d->buf[0] = id;
		d->buf[1] = val;
		ret = hid_hw_output_report(d->hdev, d->buf, 2);
	}
	return ret < 0 ? ret : 0;
}

static int aak_led_set(struct led_classdev *cdev, enum led_brightness b)
{
	struct aak_led *led = container_of(cdev, struct aak_led, cdev);
	struct aak_data *d = hid_get_drvdata(led->hdev);
	int ret;

	led->state = b ? 1 : 0;
	ret = aak_send(d, led->report_id, led->state);
	if (ret)
		hid_warn(led->hdev, "%s: output report %#x failed: %d\n",
			 cdev->name, led->report_id, ret);
	return ret;
}

static int aak_register_led(struct aak_data *d, struct aak_led *led,
			    const char *name, const char *trigger, u8 id)
{
	led->hdev = d->hdev;
	led->report_id = id;
	led->cdev.name = name;
	led->cdev.default_trigger = trigger;
	led->cdev.max_brightness = 1;
	led->cdev.brightness_set_blocking = aak_led_set;
	led->cdev.flags = LED_HW_PLUGGABLE;
	return led_classdev_register(&d->hdev->dev, &led->cdev);
}

static int aak_input_mapping(struct hid_device *hdev, struct hid_input *hi,
			     struct hid_field *field, struct hid_usage *usage,
			     unsigned long **bit, int *max)
{
	if (usage->hid == AAK_USAGE_MICKEY &&
	    field->application == AAK_APP_VENDOR) {
		hid_map_usage_clear(hi, usage, bit, max, EV_KEY, KEY_MICMUTE);
		return 1;
	}
	return 0;
}

static int aak_input_configured(struct hid_device *hdev, struct hid_input *hi)
{
	struct aak_data *d = hid_get_drvdata(hdev);

	if (d && hi->application == AAK_APP_VENDOR &&
	    test_bit(KEY_MICMUTE, hi->input->keybit))
		d->mic_input = hi->input;
	return 0;
}

/* The parsed bit 0 is always 0 (the EC sets bit 3): swallow it. */
static int aak_event(struct hid_device *hdev, struct hid_field *field,
		     struct hid_usage *usage, __s32 value)
{
	return usage->hid == AAK_USAGE_MICKEY ? 1 : 0;
}

static void aak_key_stroke(struct input_dev *input, unsigned int code)
{
	input_report_key(input, code, 1);
	input_sync(input);
	input_report_key(input, code, 0);
	input_sync(input);
}

static int aak_raw_event(struct hid_device *hdev, struct hid_report *report,
			 u8 *data, int size)
{
	struct aak_data *d = hid_get_drvdata(hdev);

	if (d && d->hotkeys && report->type == HID_INPUT_REPORT && size >= 2 &&
	    data[0] == AAK_RID_EC_HOTKEY) {
		if (data[1] == AAK_HOTKEY_TOUCHPAD_OFF)
			aak_key_stroke(d->hotkeys, KEY_TOUCHPAD_OFF);
		else if (data[1] == AAK_HOTKEY_TOUCHPAD_ON)
			aak_key_stroke(d->hotkeys, KEY_TOUCHPAD_ON);
		return 0;
	}

	if (!d || !d->mic_input || report->type != HID_INPUT_REPORT ||
	    size < 2 || data[0] != AAK_RID_MIC)
		return 0;

	if (data[1] == AAK_MICKEY_PRESS) {
		/* The EC sends no usable release; emit a full key stroke. */
		input_report_key(d->mic_input, KEY_MICMUTE, 1);
		input_sync(d->mic_input);
		input_report_key(d->mic_input, KEY_MICMUTE, 0);
		input_sync(d->mic_input);
	}
	return 0;
}

static int aak_register_hotkeys(struct aak_data *d)
{
	struct hid_device *hdev = d->hdev;
	struct input_dev *input;
	int ret;

	input = devm_input_allocate_device(&hdev->dev);
	if (!input)
		return -ENOMEM;

	input->name = "Acer EC hotkeys";
	input->phys = hdev->phys;
	input->id.bustype = hdev->bus;
	input->id.vendor = hdev->vendor;
	input->id.product = hdev->product;
	input->id.version = hdev->version;
	input->dev.parent = &hdev->dev;
	input_set_capability(input, EV_KEY, KEY_TOUCHPAD_OFF);
	input_set_capability(input, EV_KEY, KEY_TOUCHPAD_ON);

	ret = input_register_device(input);
	if (ret) {
		hid_warn(hdev, "cannot register the EC hotkey input: %d\n", ret);
		return 0;	/* hid-generic behaviour still works */
	}
	d->hotkeys = input;
	return 0;
}

static int aak_probe(struct hid_device *hdev, const struct hid_device_id *id)
{
	struct aak_data *d;
	int ret;

	d = devm_kzalloc(&hdev->dev, sizeof(*d), GFP_KERNEL);
	if (!d)
		return -ENOMEM;
	d->buf = devm_kzalloc(&hdev->dev, 2, GFP_KERNEL);
	if (!d->buf)
		return -ENOMEM;
	d->hdev = hdev;
	mutex_init(&d->lock);
	hid_set_drvdata(hdev, d);

	/* Same input layout as hid-generic (input4/5/6 per application). */
	hdev->quirks |= HID_QUIRK_INPUT_PER_APP;

	ret = hid_parse(hdev);
	if (ret)
		return ret;

	ret = hid_hw_start(hdev, HID_CONNECT_DEFAULT);
	if (ret)
		return ret;

	/* 2-0071 (vendor/battery pages): hid-generic plus the EC hotkeys. */
	if (!aak_has_output(hdev, AAK_RID_MIC, AAK_APP_VENDOR))
		return aak_register_hotkeys(d);

	if (!d->mic_input)
		hid_warn(hdev, "no input device for FF01:0080, no KEY_MICMUTE\n");

	ret = aak_register_led(d, &d->mic, "platform::" LED_FUNCTION_MICMUTE,
			       "audio-micmute", AAK_RID_MIC);
	if (ret)
		goto err_stop;

	if (aak_has_output(hdev, AAK_RID_RADIO, AAK_APP_RADIO)) {
		ret = aak_register_led(d, &d->radio, "platform::airplane",
				       "rfkill-none", AAK_RID_RADIO);
		if (ret) {
			led_classdev_unregister(&d->mic.cdev);
			goto err_stop;
		}
	}
	d->leds = true;
	return 0;

err_stop:
	hid_hw_stop(hdev);
	return ret;
}

static void aak_remove(struct hid_device *hdev)
{
	struct aak_data *d = hid_get_drvdata(hdev);

	/* LED unregister writes LED_OFF: do it while the transport is up. */
	if (d->leds) {
		if (d->radio.cdev.dev)
			led_classdev_unregister(&d->radio.cdev);
		led_classdev_unregister(&d->mic.cdev);
	}
	hid_hw_stop(hdev);
}

/* The EC may lose the LED state across suspend or a reset: restore it. */
static void aak_restore_leds(struct aak_data *d)
{
	if (!d->leds)
		return;
	aak_send(d, AAK_RID_MIC, d->mic.state);
	if (d->radio.cdev.dev)
		aak_send(d, AAK_RID_RADIO, d->radio.state);
}

static int aak_resume(struct hid_device *hdev)
{
	aak_restore_leds(hid_get_drvdata(hdev));
	return 0;
}

static int aak_reset_resume(struct hid_device *hdev)
{
	if (hdev->claimed & HID_CLAIMED_INPUT)
		hidinput_reset_resume(hdev);
	aak_restore_leds(hid_get_drvdata(hdev));
	return 0;
}

static const struct hid_device_id aak_devices[] = {
	{ HID_I2C_DEVICE(USB_VENDOR_ID_ACER, ACER_ASPIRE_AI_EC_KBD) },
	{ }
};
MODULE_DEVICE_TABLE(hid, aak_devices);

static struct hid_driver aak_driver = {
	.name = "hid-acer-aspire-kbd",
	.id_table = aak_devices,
	.probe = aak_probe,
	.remove = aak_remove,
	.raw_event = aak_raw_event,
	.event = aak_event,
	.input_mapping = aak_input_mapping,
	.input_configured = aak_input_configured,
	.resume = pm_ptr(aak_resume),
	.reset_resume = pm_ptr(aak_reset_resume),
};
module_hid_driver(aak_driver);

MODULE_DESCRIPTION("Acer Aspire 14/16 AI EC keyboard: mic-mute and touchpad keys, mic-mute and airplane LEDs");
MODULE_LICENSE("GPL");
