// SPDX-License-Identifier: GPL-2.0
/*
 * Himax HM1092 monochrome near-infrared image sensor driver.
 *
 * Copyright (c) 2026 Ramshouriesh R <rshouriesh@xxxxxxxxx>
 *
 * Built out of tree by snapdragon-nix (pkgs/hm1092). It used to be kernel
 * patch 2562 "media: i2c: hm1092: add Himax HM1092 mono NIR sensor driver",
 * v5 of Ramshouriesh R's series with local additions (listed in
 * default.nix). The patch's authorship, kept here:
 *   From: Ramshouriesh R <rshouriesh@xxxxxxxxx>
 *   Signed-off-by: Ramshouriesh R <rshouriesh@xxxxxxxxx>
 */

#include <linux/clk.h>
#include <linux/delay.h>
#include <linux/gpio/consumer.h>
#include <linux/i2c.h>
#include <linux/leds.h>
#include <linux/log2.h>
#include <linux/module.h>
#include <linux/pm_runtime.h>
#include <linux/regulator/consumer.h>
#include <media/v4l2-cci.h>
#include <media/v4l2-ctrls.h>
#include <media/v4l2-device.h>
#include <media/v4l2-fwnode.h>

#define HM1092_LINK_FREQ_400MHZ		400000000ULL
#define HM1092_MCLK			24000000
#define HM1092_BITS_PER_SAMPLE		10

/*
 * Chip ID: 0x1091 at registers 0x0000/0x0001. The part does not answer a
 * 16-bit burst read there (it returns 0x10 0xff), so read both bytes
 * separately.
 */
#define HM1092_REG_CHIP_ID_H		CCI_REG8(0x0000)
#define HM1092_REG_CHIP_ID_L		CCI_REG8(0x0001)

#define HM1092_REG_EXPOSURE_H		CCI_REG8(0x0202)
#define HM1092_REG_EXPOSURE_L		CCI_REG8(0x0203)
#define HM1092_REG_ANALOG_GAIN		CCI_REG8(0x0205)

#define HM1092_EXPOSURE_MIN		2
#define HM1092_EXPOSURE_MAX_MARGIN	4
#define HM1092_EXPOSURE_DEF		190
/*
 * Analogue gain register 0x0205: bits 6:4 coarse (x2 per step, 0..6),
 * bits 3:0 fine (x(1 + n/16)); gain = 2^coarse * (1 + fine/16), bit 7
 * unused. Measured on the sensor: fine 0..15 nearly doubles the signal,
 * each coarse step doubles it, coarse 7 equals coarse 6. The control is
 * linear in 1/16 steps (16 = 1x) and converted below.
 */
#define HM1092_ANALOG_GAIN_MIN		16		/* 1x */
#define HM1092_ANALOG_GAIN_MAX		(31 << 6)	/* 2^6 * 31/16 ~ 124x */
#define HM1092_ANALOG_GAIN_DEF		64		/* 4x, register 0x20 */
#define HM1092_ANALOG_GAIN_COARSE_MAX	6

/*
 * Grouped parameter hold: exposure and gain only take effect on the
 * hold -> release edge (the init table ends with the same 01/00 pair).
 */
#define HM1092_REG_GROUP_HOLD		CCI_REG8(0x0104)

#define HM1092_REG_STREAM		CCI_REG8(0x0100)
#define HM1092_REG_ORIENTATION		CCI_REG8(0x0101)
#define HM1092_ORIENT_HFLIP		BIT(0)
#define HM1092_ORIENT_VFLIP		BIT(1)
#define HM1092_STREAM_STANDBY		0x00
#define HM1092_STREAM_ON		0x01

#define HM1092_REG_TEST_PATTERN		CCI_REG8(0x0601)
#define HM1092_TEST_PATTERN_MAX		4

/*
 * Pixel array geometry, as programmed by the streaming init sequence:
 * the readout window spans X_ADDR [0x0030..0x04ad] and Y_ADDR
 * [0x0008..0x02d5], i.e. a 1150x718 active area whose bottom-right corner
 * is the last addressable pixel. There is a single fixed mode that 2x bins
 * this window down to the 560x360 output.
 */
#define HM1092_NATIVE_WIDTH		1198U
#define HM1092_NATIVE_HEIGHT		726U
#define HM1092_ACTIVE_LEFT		48U
#define HM1092_ACTIVE_TOP		8U
#define HM1092_ACTIVE_WIDTH		1150U
#define HM1092_ACTIVE_HEIGHT		718U

static const struct cci_reg_sequence hm1092_init_regs[] = {
	{ CCI_REG8(0x0103), 0x00 },
	{ CCI_REG8(0x030a), 0x05 },
	{ CCI_REG8(0x030d), 0x0c },
	{ CCI_REG8(0x030f), 0x5a },
	{ CCI_REG8(0x0307), 0x00 },
	{ CCI_REG8(0x0309), 0x01 },
	{ CCI_REG8(0x0387), 0x01 },
	{ CCI_REG8(0x0100), 0x02 },
	{ CCI_REG8(0x4265), 0x02 },
	{ CCI_REG8(0x4002), 0x2b },
	{ CCI_REG8(0x4001), 0x00 },
	{ CCI_REG8(0x0101), 0x03 },
	{ CCI_REG8(0x4024), 0x40 },
	{ CCI_REG8(0x0203), 0xbe },
	{ CCI_REG8(0x0202), 0x00 },
	{ CCI_REG8(0x0341), 0xee },
	{ CCI_REG8(0x0340), 0x02 },
	{ CCI_REG8(0x0343), 0x50 },
	{ CCI_REG8(0x0342), 0x06 },
	{ CCI_REG8(0x0345), 0x30 },
	{ CCI_REG8(0x0344), 0x00 },
	{ CCI_REG8(0x0349), 0xad },
	{ CCI_REG8(0x0348), 0x04 },
	{ CCI_REG8(0x0347), 0x08 },
	{ CCI_REG8(0x0346), 0x00 },
	{ CCI_REG8(0x034b), 0xd5 },
	{ CCI_REG8(0x034a), 0x02 },
	{ CCI_REG8(0x5015), 0xb3 },
	{ CCI_REG8(0x0350), 0x53 },
	{ CCI_REG8(0x0361), 0x30 },
	{ CCI_REG8(0x0360), 0x00 },
	{ CCI_REG8(0x034d), 0x30 },
	{ CCI_REG8(0x034c), 0x02 },
	{ CCI_REG8(0x034f), 0x68 },
	{ CCI_REG8(0x034e), 0x01 },
	{ CCI_REG8(0x0390), 0x03 },
	{ CCI_REG8(0x0383), 0x00 },
	{ CCI_REG8(0x0387), 0x10 },
	{ CCI_REG8(0x50dd), 0x01 },
	{ CCI_REG8(0x50cb), 0x21 },
	{ CCI_REG8(0x5005), 0x28 },
	{ CCI_REG8(0x5004), 0x40 },
	{ CCI_REG8(0x5007), 0x28 },
	{ CCI_REG8(0x5006), 0x40 },
	{ CCI_REG8(0x5011), 0x00 },
	{ CCI_REG8(0x501d), 0x4c },
	{ CCI_REG8(0x5013), 0x03 },
	{ CCI_REG8(0x4131), 0x01 },
	{ CCI_REG8(0x5283), 0x03 },
	{ CCI_REG8(0x5282), 0xff },
	{ CCI_REG8(0x5010), 0x20 },
	{ CCI_REG8(0x4132), 0x20 },
	{ CCI_REG8(0x50d5), 0xe0 },
	{ CCI_REG8(0x50d7), 0x12 },
	{ CCI_REG8(0x50bb), 0x14 },
	{ CCI_REG8(0x50b7), 0x00 },
	{ CCI_REG8(0x50b9), 0xff },
	{ CCI_REG8(0x50b8), 0x70 },
	{ CCI_REG8(0x50ba), 0xff },
	{ CCI_REG8(0x50fa), 0x02 },
	{ CCI_REG8(0x50b4), 0x00 },
	{ CCI_REG8(0x50a2), 0x0b },
	{ CCI_REG8(0x50ad), 0x07 },
	{ CCI_REG8(0x50ac), 0x24 },
	{ CCI_REG8(0x50af), 0x40 },
	{ CCI_REG8(0x50ae), 0x20 },
	{ CCI_REG8(0x50ab), 0x07 },
	{ CCI_REG8(0x50aa), 0x22 },
	{ CCI_REG8(0x50a7), 0x00 },
	{ CCI_REG8(0x50a6), 0x00 },
	{ CCI_REG8(0x5099), 0x11 },
	{ CCI_REG8(0x509b), 0x03 },
	{ CCI_REG8(0x50b3), 0x04 },
	{ CCI_REG8(0x50a0), 0x30 },
	{ CCI_REG8(0x5098), 0x00 },
	{ CCI_REG8(0x52f2), 0x53 },
	{ CCI_REG8(0x5209), 0x0c },
	{ CCI_REG8(0x5216), 0x02 },
	{ CCI_REG8(0x521e), 0x01 },
	{ CCI_REG8(0x50e8), 0x00 },
	{ CCI_REG8(0x5200), 0x60 },
	{ CCI_REG8(0x5202), 0x00 },
	{ CCI_REG8(0x5201), 0x80 },
	{ CCI_REG8(0x5203), 0x01 },
	{ CCI_REG8(0x5208), 0x0b },
	{ CCI_REG8(0x520d), 0x40 },
	{ CCI_REG8(0x520c), 0x15 },
	{ CCI_REG8(0x5215), 0x04 },
	{ CCI_REG8(0x50ea), 0x74 },
	{ CCI_REG8(0x5214), 0x28 },
	{ CCI_REG8(0x5218), 0x07 },
	{ CCI_REG8(0x5217), 0x01 },
	{ CCI_REG8(0x0310), 0x00 },
	{ CCI_REG8(0x4b31), 0x06 },
	{ CCI_REG8(0x4b3b), 0x02 },
	{ CCI_REG8(0x4b45), 0x01 },
	{ CCI_REG8(0x4b44), 0x0c },
	{ CCI_REG8(0x4b47), 0x00 },
	{ CCI_REG8(0x5101), 0x13 },
	{ CCI_REG8(0x5100), 0x03 },
	{ CCI_REG8(0x5103), 0x33 },
	{ CCI_REG8(0x5102), 0x23 },
	{ CCI_REG8(0x5105), 0x42 },
	{ CCI_REG8(0x5104), 0x43 },
	{ CCI_REG8(0x5106), 0x40 },
	{ CCI_REG8(0x5119), 0x00 },
	{ CCI_REG8(0x5118), 0x00 },
	{ CCI_REG8(0x511b), 0x00 },
	{ CCI_REG8(0x511a), 0x00 },
	{ CCI_REG8(0x511d), 0x00 },
	{ CCI_REG8(0x511c), 0x00 },
	{ CCI_REG8(0x511e), 0x00 },
	{ CCI_REG8(0x5131), 0x23 },
	{ CCI_REG8(0x5130), 0x13 },
	{ CCI_REG8(0x5133), 0x43 },
	{ CCI_REG8(0x5132), 0x33 },
	{ CCI_REG8(0x5135), 0x40 },
	{ CCI_REG8(0x5134), 0x42 },
	{ CCI_REG8(0x5136), 0x40 },
	{ CCI_REG8(0x5149), 0x01 },
	{ CCI_REG8(0x5148), 0x01 },
	{ CCI_REG8(0x514b), 0x01 },
	{ CCI_REG8(0x514a), 0x01 },
	{ CCI_REG8(0x514d), 0x01 },
	{ CCI_REG8(0x514c), 0x01 },
	{ CCI_REG8(0x514e), 0x01 },
	{ CCI_REG8(0x51c0), 0x00 },
	{ CCI_REG8(0x51c6), 0x00 },
	{ CCI_REG8(0x51cc), 0x00 },
	{ CCI_REG8(0x51d2), 0x00 },
	{ CCI_REG8(0x51d8), 0x00 },
	{ CCI_REG8(0x51c1), 0x81 },
	{ CCI_REG8(0x51c7), 0x81 },
	{ CCI_REG8(0x51cd), 0x81 },
	{ CCI_REG8(0x51d3), 0x81 },
	{ CCI_REG8(0x51d9), 0x81 },
	{ CCI_REG8(0x51c2), 0xec },
	{ CCI_REG8(0x51c8), 0xec },
	{ CCI_REG8(0x51ce), 0xec },
	{ CCI_REG8(0x51d4), 0xec },
	{ CCI_REG8(0x51da), 0xec },
	{ CCI_REG8(0x51c3), 0x00 },
	{ CCI_REG8(0x51c9), 0x00 },
	{ CCI_REG8(0x51cf), 0x00 },
	{ CCI_REG8(0x51d5), 0x00 },
	{ CCI_REG8(0x51db), 0x00 },
	{ CCI_REG8(0x51c4), 0x55 },
	{ CCI_REG8(0x51ca), 0x55 },
	{ CCI_REG8(0x51d0), 0x54 },
	{ CCI_REG8(0x51d6), 0x53 },
	{ CCI_REG8(0x51dc), 0x53 },
	{ CCI_REG8(0x51c5), 0x44 },
	{ CCI_REG8(0x51cb), 0x24 },
	{ CCI_REG8(0x51d1), 0x24 },
	{ CCI_REG8(0x51d7), 0x14 },
	{ CCI_REG8(0x51dd), 0x14 },
	{ CCI_REG8(0x51e0), 0x09 },
	{ CCI_REG8(0x51e2), 0x04 },
	{ CCI_REG8(0x51e4), 0x08 },
	{ CCI_REG8(0x51e6), 0x08 },
	{ CCI_REG8(0x51e1), 0x03 },
	{ CCI_REG8(0x51e3), 0x03 },
	{ CCI_REG8(0x51e5), 0x07 },
	{ CCI_REG8(0x51e8), 0x04 },
	{ CCI_REG8(0x51e7), 0x07 },
	{ CCI_REG8(0x51e9), 0x46 },
	{ CCI_REG8(0x51eb), 0x62 },
	{ CCI_REG8(0x51ea), 0x43 },
	{ CCI_REG8(0x51ed), 0x00 },
	{ CCI_REG8(0x51ec), 0x61 },
	{ CCI_REG8(0x51ee), 0x00 },
	{ CCI_REG8(0x5206), 0x80 },
	{ CCI_REG8(0x3110), 0x02 },
	{ CCI_REG8(0x3704), 0x02 },
	{ CCI_REG8(0x3704), 0x02 },
	{ CCI_REG8(0x4b20), 0x9e },
	{ CCI_REG8(0x4b18), 0x00 },
	{ CCI_REG8(0x4b3e), 0x00 },
	{ CCI_REG8(0x4b0e), 0x0e },
	{ CCI_REG8(0x4800), 0xac },
	{ CCI_REG8(0x0104), 0x01 },
	{ CCI_REG8(0x0104), 0x00 },
	{ CCI_REG8(0x4801), 0xae },
	{ CCI_REG8(0x0000), 0x00 },
	{ CCI_REG8(0x0037), 0x30 },
};

struct hm1092_mode {
	u32 width;
	u32 height;
	u32 hts;
	u32 vts;
};

static const struct hm1092_mode hm1092_mode_560x360 = {
	.width = 560,
	.height = 360,
	.hts = 0x0650,
	.vts = 0x02ee,
};

static const char * const hm1092_supply_names[] = {
	"dovdd",
	"avdd",
	"dvdd",
};

/*
 * The available HM1092 documentation does not describe the test patterns.
 * Their names are based on observed output from hardware testing.
 */
static const char * const hm1092_test_pattern_menu[] = {
	"Disabled",
	"Solid Color Fill",
	"Standard Color Bars",
	"Fade To Grey Color Bars",
	"Pseudorandom data",
};

static const s64 hm1092_link_freq_menu[] = {
	HM1092_LINK_FREQ_400MHZ,
};

struct hm1092 {
	struct device *dev;
	struct v4l2_subdev sd;
	struct media_pad pad;
	struct v4l2_ctrl_handler ctrl_handler;
	struct regmap *regmap;
	struct clk *img_clk;
	struct gpio_desc *reset;
	struct regulator_bulk_data supplies[ARRAY_SIZE(hm1092_supply_names)];
	struct v4l2_ctrl *link_freq;
	struct v4l2_ctrl *pixel_rate;
	struct v4l2_ctrl *hblank;
	struct v4l2_ctrl *vblank;
	struct v4l2_ctrl *exposure;
	struct v4l2_ctrl *hflip;
	struct v4l2_ctrl *vflip;
	u8 mipi_lanes;

	/* Optional IR illuminator referenced by the "leds" phandle. */
	struct led_classdev *ir_led;
};

static inline struct hm1092 *to_hm1092(struct v4l2_subdev *sd)
{
	return container_of(sd, struct hm1092, sd);
}

static bool ir_led_enable = true;
module_param_named(ir_led, ir_led_enable, bool, 0644);
MODULE_PARM_DESC(ir_led, "Light the IR illuminator while streaming (default: on)");

/*
 * The IR illuminator burns steadily at its maximum brightness (its LED
 * driver's DT current limit) for as long as the sensor streams, so every
 * frame is lit the same way.
 */
static void hm1092_ir_led_set(struct hm1092 *hm1092, bool on)
{
	int ret;

	if (!hm1092->ir_led)
		return;

	ret = led_set_brightness_sync(hm1092->ir_led,
				      on && ir_led_enable ? hm1092->ir_led->max_brightness : LED_OFF);
	if (ret)
		dev_warn(hm1092->dev, "IR illuminator %s failed: %d\n",
			 on ? "on" : "off", ret);
}

static u8 hm1092_gain_to_reg(u32 gain)
{
	u32 coarse, fine;

	gain = clamp_t(u32, gain, HM1092_ANALOG_GAIN_MIN, HM1092_ANALOG_GAIN_MAX);
	coarse = min_t(u32, ilog2(gain >> 4), HM1092_ANALOG_GAIN_COARSE_MAX);
	fine = min((gain >> coarse) - 16, 15U);

	return coarse << 4 | fine;
}

static int hm1092_set_ctrl(struct v4l2_ctrl *ctrl)
{
	struct hm1092 *hm1092 = container_of(ctrl->handler, struct hm1092,
					     ctrl_handler);
	int ret;

	/*
	 * The control value is cached by the framework and (re)applied from
	 * hm1092_enable_streams() once the device is powered up for streaming.
	 */
	if (pm_runtime_get_if_in_use(hm1092->dev) == 0)
		return 0;

	switch (ctrl->id) {
	case V4L2_CID_EXPOSURE:
		ret = cci_write(hm1092->regmap, HM1092_REG_GROUP_HOLD, 1, NULL);
		cci_write(hm1092->regmap, HM1092_REG_EXPOSURE_H,
			  (ctrl->val >> 8) & 0xff, &ret);
		cci_write(hm1092->regmap, HM1092_REG_EXPOSURE_L,
			  ctrl->val & 0xff, &ret);
		cci_write(hm1092->regmap, HM1092_REG_GROUP_HOLD, 0, &ret);
		break;
	case V4L2_CID_ANALOGUE_GAIN:
		ret = cci_write(hm1092->regmap, HM1092_REG_GROUP_HOLD, 1, NULL);
		cci_write(hm1092->regmap, HM1092_REG_ANALOG_GAIN,
			  hm1092_gain_to_reg(ctrl->val), &ret);
		cci_write(hm1092->regmap, HM1092_REG_GROUP_HOLD, 0, &ret);
		break;
	case V4L2_CID_TEST_PATTERN:
		ret = cci_write(hm1092->regmap, HM1092_REG_TEST_PATTERN,
				ctrl->val, NULL);
		break;
	case V4L2_CID_HFLIP:
	case V4L2_CID_VFLIP:
		ret = cci_write(hm1092->regmap, HM1092_REG_GROUP_HOLD, 1, NULL);
		cci_write(hm1092->regmap, HM1092_REG_ORIENTATION,
			  (hm1092->hflip->val ? HM1092_ORIENT_HFLIP : 0) |
			  (hm1092->vflip->val ? HM1092_ORIENT_VFLIP : 0), &ret);
		cci_write(hm1092->regmap, HM1092_REG_GROUP_HOLD, 0, &ret);
		break;
	default:
		ret = -EINVAL;
		break;
	}

	pm_runtime_put(hm1092->dev);

	return ret;
}

static const struct v4l2_ctrl_ops hm1092_ctrl_ops = {
	.s_ctrl = hm1092_set_ctrl,
};

static int hm1092_init_controls(struct hm1092 *hm1092)
{
	struct v4l2_ctrl_handler *ctrl_hdlr = &hm1092->ctrl_handler;
	const struct hm1092_mode *mode = &hm1092_mode_560x360;
	struct v4l2_fwnode_device_properties props;
	s64 hblank, pixel_rate;
	int ret;

	ret = v4l2_fwnode_device_parse(hm1092->dev, &props);
	if (ret)
		return ret;

	v4l2_ctrl_handler_init(ctrl_hdlr, 10);

	hm1092->link_freq = v4l2_ctrl_new_int_menu(ctrl_hdlr,
						   &hm1092_ctrl_ops,
						   V4L2_CID_LINK_FREQ,
						   0, 0,
						   hm1092_link_freq_menu);

	pixel_rate = div_u64(HM1092_LINK_FREQ_400MHZ * 2 * hm1092->mipi_lanes,
			     HM1092_BITS_PER_SAMPLE);
	hm1092->pixel_rate = v4l2_ctrl_new_std(ctrl_hdlr, &hm1092_ctrl_ops,
					       V4L2_CID_PIXEL_RATE, 0,
					       pixel_rate, 1, pixel_rate);

	hblank = mode->hts - mode->width;
	hm1092->hblank = v4l2_ctrl_new_std(ctrl_hdlr, &hm1092_ctrl_ops,
					   V4L2_CID_HBLANK, hblank, hblank, 1,
					   hblank);

	hm1092->vblank = v4l2_ctrl_new_std(ctrl_hdlr, &hm1092_ctrl_ops,
					   V4L2_CID_VBLANK,
					   mode->vts - mode->height,
					   0xffff - mode->height, 1,
					   mode->vts - mode->height);

	/*
	 * Mandatory for libcamera's raw-sensor path (analogue gain and
	 * exposure in addition to the blanking/pixel-rate controls).
	 */
	hm1092->exposure = v4l2_ctrl_new_std(ctrl_hdlr, &hm1092_ctrl_ops,
					     V4L2_CID_EXPOSURE,
					     HM1092_EXPOSURE_MIN,
					     mode->vts - HM1092_EXPOSURE_MAX_MARGIN,
					     1, HM1092_EXPOSURE_DEF);

	v4l2_ctrl_new_std(ctrl_hdlr, &hm1092_ctrl_ops, V4L2_CID_ANALOGUE_GAIN,
			  HM1092_ANALOG_GAIN_MIN, HM1092_ANALOG_GAIN_MAX, 1,
			  HM1092_ANALOG_GAIN_DEF);

	v4l2_ctrl_new_std_menu_items(ctrl_hdlr, &hm1092_ctrl_ops,
				     V4L2_CID_TEST_PATTERN,
				     ARRAY_SIZE(hm1092_test_pattern_menu) - 1,
				     0, 0, hm1092_test_pattern_menu);

	/*
	 * 0x0101 bits. The init table writes 0x03 (both set); with no flip
	 * the Acer Aspire 14 AI module reads out upright, so that is the
	 * default. Applied before stream-on (__v4l2_ctrl_handler_setup).
	 */
	hm1092->hflip = v4l2_ctrl_new_std(ctrl_hdlr, &hm1092_ctrl_ops,
					  V4L2_CID_HFLIP, 0, 1, 1, 0);
	hm1092->vflip = v4l2_ctrl_new_std(ctrl_hdlr, &hm1092_ctrl_ops,
					  V4L2_CID_VFLIP, 0, 1, 1, 0);
	v4l2_ctrl_cluster(2, &hm1092->hflip);

	v4l2_ctrl_new_fwnode_properties(ctrl_hdlr, &hm1092_ctrl_ops, &props);

	if (ctrl_hdlr->error) {
		ret = ctrl_hdlr->error;
		goto err_free;
	}

	hm1092->link_freq->flags |= V4L2_CTRL_FLAG_READ_ONLY;
	hm1092->hblank->flags |= V4L2_CTRL_FLAG_READ_ONLY;
	hm1092->vblank->flags |= V4L2_CTRL_FLAG_READ_ONLY;

	hm1092->sd.ctrl_handler = ctrl_hdlr;

	return 0;

err_free:
	v4l2_ctrl_handler_free(ctrl_hdlr);

	return ret;
}

static void hm1092_update_pad_format(struct v4l2_mbus_framefmt *fmt)
{
	fmt->width = hm1092_mode_560x360.width;
	fmt->height = hm1092_mode_560x360.height;
	fmt->code = MEDIA_BUS_FMT_Y10_1X10;
	fmt->field = V4L2_FIELD_NONE;
	fmt->colorspace = V4L2_COLORSPACE_RAW;
	fmt->ycbcr_enc = V4L2_YCBCR_ENC_DEFAULT;
	fmt->quantization = V4L2_QUANTIZATION_DEFAULT;
	fmt->xfer_func = V4L2_XFER_FUNC_NONE;
}

static int hm1092_enable_streams(struct v4l2_subdev *sd,
				 struct v4l2_subdev_state *state,
				 u32 pad, u64 streams_mask)
{
	struct hm1092 *hm1092 = to_hm1092(sd);
	int ret;

	ret = pm_runtime_resume_and_get(hm1092->dev);
	if (ret)
		return ret;

	ret = cci_multi_reg_write(hm1092->regmap, hm1092_init_regs,
				  ARRAY_SIZE(hm1092_init_regs), NULL);
	if (ret) {
		dev_err(hm1092->dev, "failed to write init registers\n");
		goto out;
	}

	ret = __v4l2_ctrl_handler_setup(hm1092->sd.ctrl_handler);
	if (ret)
		goto out;

	ret = cci_write(hm1092->regmap, HM1092_REG_STREAM,
			HM1092_STREAM_ON, NULL);
	if (ret) {
		dev_err(hm1092->dev, "failed to start streaming\n");
	} else {
		hm1092_ir_led_set(hm1092, true);
	}

out:
	if (ret)
		pm_runtime_put(hm1092->dev);

	return ret;
}

static int hm1092_disable_streams(struct v4l2_subdev *sd,
				  struct v4l2_subdev_state *state,
				  u32 pad, u64 streams_mask)
{
	struct hm1092 *hm1092 = to_hm1092(sd);
	int ret;

	hm1092_ir_led_set(hm1092, false);

	ret = cci_write(hm1092->regmap, HM1092_REG_STREAM,
			HM1092_STREAM_STANDBY, NULL);
	pm_runtime_put(hm1092->dev);

	return ret;
}

static int hm1092_enum_mbus_code(struct v4l2_subdev *sd,
				 struct v4l2_subdev_state *state,
				 struct v4l2_subdev_mbus_code_enum *code)
{
	if (code->index)
		return -EINVAL;

	code->code = MEDIA_BUS_FMT_Y10_1X10;

	return 0;
}

static int hm1092_enum_frame_size(struct v4l2_subdev *sd,
				  struct v4l2_subdev_state *state,
				  struct v4l2_subdev_frame_size_enum *fse)
{
	if (fse->index)
		return -EINVAL;

	if (fse->code != MEDIA_BUS_FMT_Y10_1X10)
		return -EINVAL;

	fse->min_width = hm1092_mode_560x360.width;
	fse->max_width = hm1092_mode_560x360.width;
	fse->min_height = hm1092_mode_560x360.height;
	fse->max_height = hm1092_mode_560x360.height;

	return 0;
}

static int hm1092_get_selection(struct v4l2_subdev *sd,
				struct v4l2_subdev_state *state,
				struct v4l2_subdev_selection *sel)
{
	switch (sel->target) {
	case V4L2_SEL_TGT_CROP:
	case V4L2_SEL_TGT_CROP_DEFAULT:
	case V4L2_SEL_TGT_CROP_BOUNDS:
		sel->r.left = HM1092_ACTIVE_LEFT;
		sel->r.top = HM1092_ACTIVE_TOP;
		sel->r.width = HM1092_ACTIVE_WIDTH;
		sel->r.height = HM1092_ACTIVE_HEIGHT;
		return 0;
	case V4L2_SEL_TGT_NATIVE_SIZE:
		sel->r.left = 0;
		sel->r.top = 0;
		sel->r.width = HM1092_NATIVE_WIDTH;
		sel->r.height = HM1092_NATIVE_HEIGHT;
		return 0;
	default:
		return -EINVAL;
	}
}

static int hm1092_init_state(struct v4l2_subdev *sd,
			     struct v4l2_subdev_state *state)
{
	hm1092_update_pad_format(v4l2_subdev_state_get_format(state, 0));

	return 0;
}

static const struct v4l2_subdev_video_ops hm1092_video_ops = {
	.s_stream = v4l2_subdev_s_stream_helper,
};

static const struct v4l2_subdev_pad_ops hm1092_pad_ops = {
	.set_fmt = v4l2_subdev_get_fmt,
	.get_fmt = v4l2_subdev_get_fmt,
	.enum_mbus_code = hm1092_enum_mbus_code,
	.enum_frame_size = hm1092_enum_frame_size,
	.get_selection = hm1092_get_selection,
	.enable_streams = hm1092_enable_streams,
	.disable_streams = hm1092_disable_streams,
};

static const struct v4l2_subdev_ops hm1092_subdev_ops = {
	.video = &hm1092_video_ops,
	.pad = &hm1092_pad_ops,
};

static const struct media_entity_operations hm1092_entity_ops = {
	.link_validate = v4l2_subdev_link_validate,
};

static const struct v4l2_subdev_internal_ops hm1092_internal_ops = {
	.init_state = hm1092_init_state,
};

static int hm1092_check_hwcfg(struct hm1092 *hm1092)
{
	struct v4l2_fwnode_endpoint bus_cfg = {
		.bus = {
			.mipi_csi2 = {
				.num_data_lanes = 1,
			},
		},
		.bus_type = V4L2_MBUS_CSI2_DPHY,
	};
	struct device *dev = hm1092->dev;
	struct fwnode_handle *ep, *fwnode = dev_fwnode(dev);
	unsigned long link_freq_bitmap;
	int ret;

	ep = fwnode_graph_get_endpoint_by_id(fwnode, 0, 0, 0);
	ret = v4l2_fwnode_endpoint_alloc_parse(ep, &bus_cfg);
	fwnode_handle_put(ep);
	if (ret)
		return dev_err_probe(dev, ret, "parsing endpoint failed\n");

	ret = v4l2_link_freq_to_bitmap(dev, bus_cfg.link_frequencies,
				       bus_cfg.nr_of_link_frequencies,
				       hm1092_link_freq_menu,
				       ARRAY_SIZE(hm1092_link_freq_menu),
				       &link_freq_bitmap);
	if (ret)
		goto out;

	if (bus_cfg.bus.mipi_csi2.num_data_lanes != 1) {
		ret = dev_err_probe(dev, -EINVAL,
				    "only 1 data lane is supported, got %u\n",
				    bus_cfg.bus.mipi_csi2.num_data_lanes);
		goto out;
	}

	hm1092->mipi_lanes = bus_cfg.bus.mipi_csi2.num_data_lanes;

out:
	v4l2_fwnode_endpoint_free(&bus_cfg);
	return ret;
}

static int hm1092_get_pm_resources(struct hm1092 *hm1092)
{
	hm1092->reset = devm_gpiod_get_optional(hm1092->dev, "reset",
						GPIOD_OUT_HIGH);
	if (IS_ERR(hm1092->reset))
		return dev_err_probe(hm1092->dev, PTR_ERR(hm1092->reset),
				     "failed to get reset gpio\n");

	for (unsigned int i = 0; i < ARRAY_SIZE(hm1092_supply_names); i++)
		hm1092->supplies[i].supply = hm1092_supply_names[i];

	return devm_regulator_bulk_get(hm1092->dev,
				       ARRAY_SIZE(hm1092_supply_names),
				       hm1092->supplies);
}

static int hm1092_power_off(struct device *dev)
{
	struct v4l2_subdev *sd = dev_get_drvdata(dev);
	struct hm1092 *hm1092 = to_hm1092(sd);

	gpiod_set_value_cansleep(hm1092->reset, 1);
	clk_disable_unprepare(hm1092->img_clk);
	regulator_bulk_disable(ARRAY_SIZE(hm1092_supply_names),
			       hm1092->supplies);

	return 0;
}

static int hm1092_power_on(struct device *dev)
{
	struct v4l2_subdev *sd = dev_get_drvdata(dev);
	struct hm1092 *hm1092 = to_hm1092(sd);
	int ret;

	/*
	 * Power-up sequence:
	 *   1. enable all rails (~3 ms ramp)
	 *   2. hold reset asserted
	 *   3. start MCLK and let the sensor clock for ~1 ms
	 *   4. release reset and wait 18 ms for the sensor to come up
	 */
	ret = regulator_bulk_enable(ARRAY_SIZE(hm1092_supply_names),
				    hm1092->supplies);
	if (ret)
		return ret;
	fsleep(3000);

	gpiod_set_value_cansleep(hm1092->reset, 1);

	ret = clk_prepare_enable(hm1092->img_clk);
	if (ret) {
		regulator_bulk_disable(ARRAY_SIZE(hm1092_supply_names),
				       hm1092->supplies);
		return ret;
	}
	fsleep(1000);

	gpiod_set_value_cansleep(hm1092->reset, 0);
	fsleep(18000);

	return 0;
}

static int hm1092_read_chip_id(struct hm1092 *hm1092)
{
	u64 hi = 0, lo = 0;
	int err = 0;
	int ret;

	ret = cci_read(hm1092->regmap, HM1092_REG_CHIP_ID_H, &hi, &err);
	if (!ret && !err)
		ret = cci_read(hm1092->regmap, HM1092_REG_CHIP_ID_L, &lo, &err);
	else
		err = ret ? ret : err;

	if (ret || err)
		return ret ? ret : err;

	/*
	 * The chip ID is 0x1091 at register 0x0000. Log rather than fail:
	 * this is the only identification the driver can give, and a
	 * stale-but-working part should still be usable.
	 */
	dev_info(hm1092->dev, "chip id 0x%02llx%02llx\n", hi, lo);

	return 0;
}

static int hm1092_get_ir_led(struct hm1092 *hm1092)
{
	struct led_classdev *cdev;

	cdev = devm_of_led_get_optional(hm1092->dev, 0);
	if (IS_ERR(cdev))
		return dev_err_probe(hm1092->dev, PTR_ERR(cdev),
				     "failed to get IR illuminator\n");
	hm1092->ir_led = cdev;

	return 0;
}

static void hm1092_remove(struct i2c_client *client)
{
	struct v4l2_subdev *sd = i2c_get_clientdata(client);
	struct hm1092 *hm1092 = to_hm1092(sd);

	hm1092_ir_led_set(hm1092, false);
	v4l2_async_unregister_subdev(sd);
	v4l2_subdev_cleanup(sd);
	media_entity_cleanup(&sd->entity);
	v4l2_ctrl_handler_free(sd->ctrl_handler);
	pm_runtime_disable(hm1092->dev);
	if (!pm_runtime_status_suspended(hm1092->dev)) {
		hm1092_power_off(hm1092->dev);
		pm_runtime_set_suspended(hm1092->dev);
	}
}

static int hm1092_probe(struct i2c_client *client)
{
	struct hm1092 *hm1092;
	unsigned long freq;
	int ret;

	hm1092 = devm_kzalloc(&client->dev, sizeof(*hm1092), GFP_KERNEL);
	if (!hm1092)
		return -ENOMEM;

	hm1092->dev = &client->dev;

	ret = hm1092_get_ir_led(hm1092);
	if (ret)
		return ret;

	hm1092->img_clk = devm_v4l2_sensor_clk_get(hm1092->dev, NULL);
	if (IS_ERR(hm1092->img_clk))
		return dev_err_probe(hm1092->dev, PTR_ERR(hm1092->img_clk),
				     "failed to get imaging clock\n");

	freq = clk_get_rate(hm1092->img_clk);
	if (freq != HM1092_MCLK)
		return dev_err_probe(hm1092->dev, -EINVAL,
				     "external clock %lu is not supported\n",
				     freq);

	v4l2_i2c_subdev_init(&hm1092->sd, client, &hm1092_subdev_ops);

	ret = hm1092_check_hwcfg(hm1092);
	if (ret)
		return ret;

	ret = hm1092_get_pm_resources(hm1092);
	if (ret)
		return ret;

	hm1092->regmap = devm_cci_regmap_init_i2c(client, 16);
	if (IS_ERR(hm1092->regmap))
		return PTR_ERR(hm1092->regmap);

	ret = hm1092_power_on(hm1092->dev);
	if (ret)
		return dev_err_probe(hm1092->dev, ret, "failed to power on\n");

	hm1092_read_chip_id(hm1092);

	ret = hm1092_init_controls(hm1092);
	if (ret)
		goto err_power_off;

	hm1092->sd.internal_ops = &hm1092_internal_ops;
	hm1092->sd.flags |= V4L2_SUBDEV_FL_HAS_DEVNODE;
	hm1092->sd.entity.ops = &hm1092_entity_ops;
	hm1092->sd.entity.function = MEDIA_ENT_F_CAM_SENSOR;
	hm1092->pad.flags = MEDIA_PAD_FL_SOURCE;
	ret = media_entity_pads_init(&hm1092->sd.entity, 1, &hm1092->pad);
	if (ret)
		goto err_ctrls;

	hm1092->sd.state_lock = hm1092->ctrl_handler.lock;
	ret = v4l2_subdev_init_finalize(&hm1092->sd);
	if (ret)
		goto err_entity;

	pm_runtime_set_active(hm1092->dev);
	pm_runtime_enable(hm1092->dev);

	ret = v4l2_async_register_subdev_sensor(&hm1092->sd);
	if (ret)
		goto err_subdev;

	pm_runtime_idle(hm1092->dev);

	return 0;

err_subdev:
	pm_runtime_disable(hm1092->dev);
	pm_runtime_set_suspended(hm1092->dev);
	v4l2_subdev_cleanup(&hm1092->sd);

err_entity:
	media_entity_cleanup(&hm1092->sd.entity);

err_ctrls:
	v4l2_ctrl_handler_free(hm1092->sd.ctrl_handler);

err_power_off:
	hm1092_power_off(hm1092->dev);

	return ret;
}

static DEFINE_RUNTIME_DEV_PM_OPS(hm1092_pm_ops, hm1092_power_off,
				 hm1092_power_on, NULL);

static const struct of_device_id hm1092_of_match[] = {
	{ .compatible = "himax,hm1092" },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(of, hm1092_of_match);

static struct i2c_driver hm1092_i2c_driver = {
	.driver = {
		.name = "hm1092",
		.pm = pm_ptr(&hm1092_pm_ops),
		.of_match_table = hm1092_of_match,
	},
	.probe = hm1092_probe,
	.remove = hm1092_remove,
};

module_i2c_driver(hm1092_i2c_driver);

MODULE_DESCRIPTION("Himax HM1092 monochrome NIR image sensor driver");
MODULE_LICENSE("GPL");
