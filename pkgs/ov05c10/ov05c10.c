// SPDX-License-Identifier: GPL-2.0+
// Copyright (C) 2025 Advanced Micro Devices, Inc.
//
// Based on AMD's v4 submission (Pratap Nirujogi, 2025-07-14). Device tree
// support (OF match, reset GPIO, supplies, chip-ID check, crop selection)
// added for Snapdragon X laptops (Acer Aspire 14 AI).
//
// Built out of tree by snapdragon-nix (pkgs/ov05c10). It used to be kernel
// patch 2560 "media: i2c: Add OV05C10 camera sensor driver"; the patch's
// authorship, kept here:
//   From: Pratap Nirujogi <pratap.nirujogi@amd.com>
//   Co-developed-by: Venkata Narendra Kumar Gutta <vengutta@amd.com>
//   Signed-off-by: Venkata Narendra Kumar Gutta <vengutta@amd.com>
//   Co-developed-by: Bin Du <bin.du@amd.com>
//   Signed-off-by: Bin Du <bin.du@amd.com>
//   Signed-off-by: Pratap Nirujogi <pratap.nirujogi@amd.com>
// v4: https://lore.kernel.org/r/20250714205805.1329403-1-pratap.nirujogi@amd.com
// The device tree adaptation is listed in default.nix.

#include <linux/bitfield.h>
#include <linux/clk.h>
#include <linux/delay.h>
#include <linux/gpio/consumer.h>
#include <linux/i2c.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/pm_runtime.h>
#include <linux/regulator/consumer.h>
#include <linux/units.h>
#include <media/v4l2-cci.h>
#include <media/v4l2-ctrls.h>
#include <media/v4l2-device.h>
#include <media/v4l2-fwnode.h>

#define DRV_NAME			"ov05c10"
#define OV05C10_REF_CLK			(24 * HZ_PER_MHZ)

#define MODE_WIDTH  2888
#define MODE_HEIGHT 1808

/*
 * Macros to define pages of register address with encoded
 * into the higher private bits.
 */
#define OV05C10_REG_PAGE_SHIFT		(CCI_REG_PRIVATE_SHIFT)
#define OV05C10_REG_PAGE_MASK		(CCI_REG_PRIVATE_MASK)
#define OV05C10_PAGE_REG8(p, x)		(((p) << OV05C10_REG_PAGE_SHIFT) | (1 << CCI_REG_WIDTH_SHIFT) | (x))
#define OV05C10_PAGE_REG16(p, x)	(((p) << OV05C10_REG_PAGE_SHIFT) | (2 << CCI_REG_WIDTH_SHIFT) | (x))
#define OV05C10_PAGE_REG24(p, x)	(((p) << OV05C10_REG_PAGE_SHIFT) | (3 << CCI_REG_WIDTH_SHIFT) | (x))
#define OV05C10_PAGE_REG32(p, x)	(((p) << OV05C10_REG_PAGE_SHIFT) | (4 << CCI_REG_WIDTH_SHIFT) | (x))
#define OV05C10_PAGE_GET(x)		FIELD_GET(OV05C10_REG_PAGE_MASK, x)

/* Page selection (present on every page) */
#define OV05C10_REG_PAGE_CTL		CCI_REG8(0xfd)
#define OV05C10_PAGE_CTL_ADDR		0xfd

/*
 * Chip ID: page 0, 0x00..0x03 read 0x43 0x05 0x56 0x10 per AMD. The
 * identifying part is the 16-bit 0x4305 at 0x0000, so match on
 * that and log the full word.
 */
#define OV05C10_REG_CHIP_ID		OV05C10_PAGE_REG32(0x00, 0x00)
#define OV05C10_CHIP_ID			0x4305
#define OV05C10_CHIP_ID_SHIFT		16

/* Control registers */
#define OV05C10_REG_TRIGGER		OV05C10_PAGE_REG8(0x01, 0x01)
#define OV05C_REG_TRIGGER_START		BIT(0)

/* Exposure control */
#define OV05C10_REG_EXPOSURE		OV05C10_PAGE_REG24(0x01, 0x02)
#define OV05C10_EXPOSURE_MAX_MARGIN	33
#define OV05C10_EXPOSURE_MIN		4
#define OV05C10_EXPOSURE_STEP		1
#define OV05C10_EXPOSURE_DEFAULT	0x40

/* V_TIMING internal */
#define OV05C10_REG_VTS			OV05C10_PAGE_REG16(0x01, 0x05)
#define OV05C10_REG_TIMING_VTS		OV05C10_PAGE_REG16(0x01, 0x35)
#define OV05C10_VTS_30FPS		1860
#define OV05C10_VTS_MAX			0x7fff

/* Test Pattern Control */
#define OV05C10_REG_TEST_PATTERN	OV05C10_PAGE_REG8(0x04, 0x12)
#define OV05C10_TEST_PATTERN_ENABLE	BIT(0)
#define OV05C10_REG_TEST_PATTERN_CTL	OV05C10_PAGE_REG8(0x04, 0xf3)
#define OV05C10_REG_TEST_PATTERN_CTL_COLOR_BAR	BIT(0)

/* Digital gain control */
#define OV05C10_REG_DGTL_GAIN		OV05C10_PAGE_REG8(0x01, 0x21)

#define OV05C10_DGTL_GAIN_MIN		0x40
#define OV05C10_DGTL_GAIN_MAX		0xff
#define OV05C10_DGTL_GAIN_DEFAULT	0x40
#define OV05C10_DGTL_GAIN_STEP		1

/* Analog gain control */
#define OV05C10_REG_ANALOG_GAIN		OV05C10_PAGE_REG8(0x01, 0x24)
#define OV05C10_ANA_GAIN_MIN		0x80
#define OV05C10_ANA_GAIN_MAX		0x07c0
#define OV05C10_ANA_GAIN_STEP		1
#define OV05C10_ANA_GAIN_DEFAULT	0x80

/* H TIMING internal */
#define OV05C10_REG_HTS			OV05C10_PAGE_REG16(0x01, 0x37)

/* Readout direction: bit 0 mirrors horizontally, bit 1 flips vertically */
#define OV05C10_REG_FLIP		OV05C10_PAGE_REG8(0x01, 0x32)
#define OV05C10_FLIP_H			BIT(0)
#define OV05C10_FLIP_V			BIT(1)
#define OV05C10_HTS_30FPS		0x0280

/*
 * Line length in units of the CSI-2 pixel rate (360 Mpix/s). The sensor's HTS
 * register (0x280) counts in internal units, so derive the line length from
 * the 30 fps frame timing instead: 360e6 / (30 * 1860) = 6451.6. This only
 * feeds V4L2_CID_HBLANK, which userspace (libcamera) uses to compute the
 * frame duration and the exposure time per line.
 */
#define OV05C10_PPL_30FPS		6452

#define OV05C10_NUM_OF_PADS 1

/* Configurations for supported link frequencies */
#define OV05C10_LINK_FREQ_900MHZ	(900 * HZ_PER_MHZ)

/* Number of lanes supported */
#define OV05C10_DATA_LANES		2

/* Bits per sample of sensor output */
#define OV05C10_BITS_PER_SAMPLE		10

enum {
	OV05C10_LINK_FREQ_900MHZ_INDEX,
};

static const char * const ov05c10_supply_names[] = {
	"dovdd",	/* Digital I/O power */
	"avdd",		/* Analog power */
	"dvdd",		/* Digital core power */
};

struct ov05c10_reg_list {
	u32 num_of_regs;
	const struct cci_reg_sequence *regs;
};

/* Mode : resolution and related config&values */
struct ov05c10_mode {
	/* Frame width */
	u32 width;
	/* Frame height */
	u32 height;
	/* number of lanes */
	u32 lanes;

	/* V-timing */
	u32 vts_def;
	u32 vts_min;

	/* Line length, in pixel-rate units */
	u32 ppl;

	/* Index of Link frequency config to be used */
	u32 link_freq_index;

	/* Default register values */
	struct ov05c10_reg_list reg_list;
};

/* 2888x1808 30fps, 1800mbps, 2lane, 24mhz */
static const struct cci_reg_sequence ov05c10_2888x1808_regs[] = {
	{ OV05C10_PAGE_REG8(0x00, 0x20),  0x00 },
	{ OV05C10_PAGE_REG8(0x00, 0x20),  0x0b },
	{ OV05C10_PAGE_REG8(0x00, 0xc1),  0x09 },
	{ OV05C10_PAGE_REG8(0x00, 0x21),  0x06 },
	{ OV05C10_PAGE_REG8(0x00, 0x14),  0x78 },
	{ OV05C10_PAGE_REG8(0x00, 0xe7),  0x03 },
	{ OV05C10_PAGE_REG8(0x00, 0xe7),  0x00 },
	{ OV05C10_PAGE_REG8(0x00, 0x21),  0x00 },
	{ OV05C10_PAGE_REG8(0x01, 0x03),  0x00 },
	{ OV05C10_PAGE_REG8(0x01, 0x04),  0x06 },
	{ OV05C10_PAGE_REG8(0x01, 0x05),  0x07 },
	{ OV05C10_PAGE_REG8(0x01, 0x06),  0x44 },
	{ OV05C10_PAGE_REG8(0x01, 0x07),  0x08 },
	{ OV05C10_PAGE_REG8(0x01, 0x1b),  0x01 },
	{ OV05C10_PAGE_REG8(0x01, 0x24),  0xff },
	{ OV05C10_PAGE_REG8(0x01, 0x32),  0x03 },
	{ OV05C10_PAGE_REG8(0x01, 0x42),  0x5d },
	{ OV05C10_PAGE_REG8(0x01, 0x43),  0x08 },
	{ OV05C10_PAGE_REG8(0x01, 0x44),  0x81 },
	{ OV05C10_PAGE_REG8(0x01, 0x46),  0x5f },
	{ OV05C10_PAGE_REG8(0x01, 0x48),  0x18 },
	{ OV05C10_PAGE_REG8(0x01, 0x49),  0x04 },
	{ OV05C10_PAGE_REG8(0x01, 0x5c),  0x18 },
	{ OV05C10_PAGE_REG8(0x01, 0x5e),  0x13 },
	{ OV05C10_PAGE_REG8(0x01, 0x70),  0x15 },
	{ OV05C10_PAGE_REG8(0x01, 0x77),  0x35 },
	{ OV05C10_PAGE_REG8(0x01, 0x79),  0x00 },
	{ OV05C10_PAGE_REG8(0x01, 0x7b),  0x08 },
	{ OV05C10_PAGE_REG8(0x01, 0x7d),  0x08 },
	{ OV05C10_PAGE_REG8(0x01, 0x7e),  0x08 },
	{ OV05C10_PAGE_REG8(0x01, 0x7f),  0x08 },
	{ OV05C10_PAGE_REG8(0x01, 0x90),  0x37 },
	{ OV05C10_PAGE_REG8(0x01, 0x91),  0x05 },
	{ OV05C10_PAGE_REG8(0x01, 0x92),  0x18 },
	{ OV05C10_PAGE_REG8(0x01, 0x93),  0x27 },
	{ OV05C10_PAGE_REG8(0x01, 0x94),  0x05 },
	{ OV05C10_PAGE_REG8(0x01, 0x95),  0x38 },
	{ OV05C10_PAGE_REG8(0x01, 0x9b),  0x00 },
	{ OV05C10_PAGE_REG8(0x01, 0x9c),  0x06 },
	{ OV05C10_PAGE_REG8(0x01, 0x9d),  0x28 },
	{ OV05C10_PAGE_REG8(0x01, 0x9e),  0x06 },
	{ OV05C10_PAGE_REG8(0x01, 0xb2),  0x0f },
	{ OV05C10_PAGE_REG8(0x01, 0xb3),  0x29 },
	{ OV05C10_PAGE_REG8(0x01, 0xbf),  0x3c },
	{ OV05C10_PAGE_REG8(0x01, 0xc2),  0x04 },
	{ OV05C10_PAGE_REG8(0x01, 0xc4),  0x00 },
	{ OV05C10_PAGE_REG8(0x01, 0xca),  0x20 },
	{ OV05C10_PAGE_REG8(0x01, 0xcb),  0x20 },
	{ OV05C10_PAGE_REG8(0x01, 0xcc),  0x28 },
	{ OV05C10_PAGE_REG8(0x01, 0xcd),  0x28 },
	{ OV05C10_PAGE_REG8(0x01, 0xce),  0x20 },
	{ OV05C10_PAGE_REG8(0x01, 0xcf),  0x20 },
	{ OV05C10_PAGE_REG8(0x01, 0xd0),  0x2a },
	{ OV05C10_PAGE_REG8(0x01, 0xd1),  0x2a },
	{ OV05C10_PAGE_REG8(0x0f, 0x00),  0x00 },
	{ OV05C10_PAGE_REG8(0x0f, 0x01),  0xa0 },
	{ OV05C10_PAGE_REG8(0x0f, 0x02),  0x48 },
	{ OV05C10_PAGE_REG8(0x0f, 0x07),  0x8f },
	{ OV05C10_PAGE_REG8(0x0f, 0x08),  0x70 },
	{ OV05C10_PAGE_REG8(0x0f, 0x09),  0x01 },
	{ OV05C10_PAGE_REG8(0x0f, 0x0b),  0x40 },
	{ OV05C10_PAGE_REG8(0x0f, 0x0d),  0x07 },
	{ OV05C10_PAGE_REG8(0x0f, 0x11),  0x33 },
	{ OV05C10_PAGE_REG8(0x0f, 0x12),  0x77 },
	{ OV05C10_PAGE_REG8(0x0f, 0x13),  0x66 },
	{ OV05C10_PAGE_REG8(0x0f, 0x14),  0x65 },
	{ OV05C10_PAGE_REG8(0x0f, 0x15),  0x37 },
	{ OV05C10_PAGE_REG8(0x0f, 0x16),  0xbf },
	{ OV05C10_PAGE_REG8(0x0f, 0x17),  0xff },
	{ OV05C10_PAGE_REG8(0x0f, 0x18),  0xff },
	{ OV05C10_PAGE_REG8(0x0f, 0x19),  0x12 },
	{ OV05C10_PAGE_REG8(0x0f, 0x1a),  0x10 },
	{ OV05C10_PAGE_REG8(0x0f, 0x1c),  0x77 },
	{ OV05C10_PAGE_REG8(0x0f, 0x1d),  0x77 },
	{ OV05C10_PAGE_REG8(0x0f, 0x20),  0x0f },
	{ OV05C10_PAGE_REG8(0x0f, 0x21),  0x0f },
	{ OV05C10_PAGE_REG8(0x0f, 0x22),  0x0f },
	{ OV05C10_PAGE_REG8(0x0f, 0x23),  0x0f },
	{ OV05C10_PAGE_REG8(0x0f, 0x2b),  0x20 },
	{ OV05C10_PAGE_REG8(0x0f, 0x2c),  0x20 },
	{ OV05C10_PAGE_REG8(0x0f, 0x2d),  0x04 },
	{ OV05C10_PAGE_REG8(0x03, 0x9d),  0x0f },
	{ OV05C10_PAGE_REG8(0x03, 0x9f),  0x40 },
	{ OV05C10_PAGE_REG8(0x00, 0x20),  0x1b },
	{ OV05C10_PAGE_REG8(0x04, 0x19),  0x60 },
	{ OV05C10_PAGE_REG8(0x02, 0x75),  0x05 },
	{ OV05C10_PAGE_REG8(0x02, 0x7f),  0x06 },
	{ OV05C10_PAGE_REG8(0x02, 0x9a),  0x03 },
	{ OV05C10_PAGE_REG8(0x02, 0xa2),  0x07 },
	{ OV05C10_PAGE_REG8(0x02, 0xa3),  0x10 },
	{ OV05C10_PAGE_REG8(0x02, 0xa5),  0x02 },
	{ OV05C10_PAGE_REG8(0x02, 0xa6),  0x0b },
	{ OV05C10_PAGE_REG8(0x02, 0xa7),  0x48 },
	{ OV05C10_PAGE_REG8(0x07, 0x42),  0x00 },
	{ OV05C10_PAGE_REG8(0x07, 0x43),  0x80 },
	{ OV05C10_PAGE_REG8(0x07, 0x44),  0x00 },
	{ OV05C10_PAGE_REG8(0x07, 0x45),  0x80 },
	{ OV05C10_PAGE_REG8(0x07, 0x46),  0x00 },
	{ OV05C10_PAGE_REG8(0x07, 0x47),  0x80 },
	{ OV05C10_PAGE_REG8(0x07, 0x48),  0x00 },
	{ OV05C10_PAGE_REG8(0x07, 0x49),  0x80 },
	{ OV05C10_PAGE_REG8(0x07, 0x00),  0xf7 },
	{ OV05C10_PAGE_REG8(0x00, 0xe7),  0x03 },
	{ OV05C10_PAGE_REG8(0x00, 0xe7),  0x00 },
	{ OV05C10_PAGE_REG8(0x00, 0x93),  0x18 },
	{ OV05C10_PAGE_REG8(0x00, 0x94),  0xff },
	{ OV05C10_PAGE_REG8(0x00, 0x95),  0xbd },
	{ OV05C10_PAGE_REG8(0x00, 0x96),  0x1a },
	{ OV05C10_PAGE_REG8(0x00, 0x98),  0x04 },
	{ OV05C10_PAGE_REG8(0x00, 0x99),  0x08 },
	{ OV05C10_PAGE_REG8(0x00, 0x9b),  0x10 },
	{ OV05C10_PAGE_REG8(0x00, 0x9c),  0x3f },
	{ OV05C10_PAGE_REG8(0x00, 0xa1),  0x05 },
	{ OV05C10_PAGE_REG8(0x00, 0xa4),  0x2f },
	{ OV05C10_PAGE_REG8(0x00, 0xc0),  0x0c },
	{ OV05C10_PAGE_REG8(0x00, 0xc1),  0x08 },
	{ OV05C10_PAGE_REG8(0x00, 0xc2),  0x00 },
	{ OV05C10_PAGE_REG8(0x00, 0xb6),  0x20 },
	{ OV05C10_PAGE_REG8(0x00, 0xbb),  0x80 },
	{ OV05C10_PAGE_REG8(0x00, 0xa0),  0x01 },
};

static const struct cci_reg_sequence mode_OV05C10_stream_on_regs[] = {
	{ OV05C10_PAGE_REG8(0x01, 0x33), 0x03 },
	{ OV05C10_PAGE_REG8(0x01, 0x01), 0x02 },
	{ OV05C10_PAGE_REG8(0x00, 0x20), 0x1f },
	{ OV05C10_PAGE_REG8(0x00, 0xfd), 0x01 },
};

static const struct cci_reg_sequence mode_OV05C10_stream_off_regs[] = {
	{ OV05C10_PAGE_REG8(0x00, 0x20), 0x5b },
	{ OV05C10_PAGE_REG8(0x01, 0x33), 0x02 },
	{ OV05C10_PAGE_REG8(0x01, 0x01), 0x02 },
};

/*
 * pixel_rate = link_freq * data-rate * nr_of_lanes / bits_per_sample
 * data rate => double data rate; number of lanes => 2; bits per pixel => 10
 */
static u64 link_freq_to_pixel_rate(u64 f, u32 lane_nr)
{
	f *= 2 * lane_nr;
	do_div(f, OV05C10_BITS_PER_SAMPLE);

	return f;
}

/* Menu items for LINK_FREQ V4L2 control */
static const s64 ov05c10_link_freq_menu_items[] = {
	OV05C10_LINK_FREQ_900MHZ,
};

/* Mode configs, currently, only support 1 mode */
static const struct ov05c10_mode ov05c10_supported_modes[] = {
	{
		.width = MODE_WIDTH,
		.height = MODE_HEIGHT,
		.vts_def = OV05C10_VTS_30FPS,
		.vts_min = OV05C10_VTS_30FPS,
		.ppl = OV05C10_PPL_30FPS,
		.lanes = 2,
		.reg_list = {
			.num_of_regs = ARRAY_SIZE(ov05c10_2888x1808_regs),
			.regs = ov05c10_2888x1808_regs,
		},
		.link_freq_index = OV05C10_LINK_FREQ_900MHZ_INDEX,
	},
};

struct ov05c10 {
	struct device *dev;
	struct v4l2_subdev sd;
	struct media_pad pad;

	/* V4L2 control handler */
	struct v4l2_ctrl_handler ctrl_handler;

	/* V4L2 Controls */
	struct v4l2_ctrl *link_freq;
	struct v4l2_ctrl *pixel_rate;
	struct v4l2_ctrl *vblank;
	struct v4l2_ctrl *hblank;
	struct v4l2_ctrl *exposure;
	struct v4l2_ctrl *hflip;
	struct v4l2_ctrl *vflip;

	struct regmap *regmap;

	/* Active-low reset (DT "reset-gpios") */
	struct gpio_desc *reset_gpio;
	/* Active-high enable (AMD ISP platform "enable" GPIO), if no reset */
	struct gpio_desc *enable_gpio;

	struct regulator_bulk_data supplies[ARRAY_SIZE(ov05c10_supply_names)];

	/* Pointer to current selected sensor mode */
	const struct ov05c10_mode *cur_mode;

	/* Menu bitmap for link_freq_ctrl */
	unsigned long link_freq_bitmap;
	struct clk *clk;

	/* Current page for sensor register control, -1 if unknown */
	int cur_page;
	u32 page_ctrl_reg;
};

static inline struct ov05c10 *to_ov05c10(struct v4l2_subdev *_sd)
{
	return container_of(_sd, struct ov05c10, sd);
}

static int ov05c10_switch_page(struct ov05c10 *ov05c10, u32 reg, int *err)
{
	u8 page = OV05C10_PAGE_GET(reg);
	int ret;

	if (page == ov05c10->cur_page)
		return 0;

	ret = cci_write(ov05c10->regmap, ov05c10->page_ctrl_reg, page, err);
	if (ret) {
		dev_err(ov05c10->dev, "Error switch page reg 0x%04x: %d\n",
			reg, ret);
		ov05c10->cur_page = -1;
		return ret;
	}

	ov05c10->cur_page = page;

	return 0;
}

static int ov05c10_reg_read(struct ov05c10 *ov05c10,
			    u32 reg, u64 *val, int *err)
{
	int ret;

	ret = ov05c10_switch_page(ov05c10, reg, err);
	if (ret)
		return ret;

	return cci_read(ov05c10->regmap, reg, val, err);
}

static int ov05c10_reg_write(struct ov05c10 *ov05c10, u32 reg, u64 val, int *err)
{
	int ret;

	ret = ov05c10_switch_page(ov05c10, reg, err);
	if (ret)
		return ret;

	ret = cci_write(ov05c10->regmap, reg, val, err);

	/*
	 * The register tables write the page register directly (the stream-on
	 * sequence ends on page 1); keep the cached page in sync.
	 */
	if (CCI_REG_ADDR(reg) == OV05C10_PAGE_CTL_ADDR)
		ov05c10->cur_page = ret ? -1 : (int)val;

	return ret;
}

static int ov05c10_cci_multi_reg_pwrite(struct ov05c10 *ov05c10,
					const struct cci_reg_sequence *regs,
					unsigned int num_regs, int *err)
{
	unsigned int i;
	int ret;

	for (i = 0; i < num_regs; i++) {
		ret = ov05c10_reg_write(ov05c10, regs[i].reg, regs[i].val, err);
		if (ret)
			return ret;
	}

	return 0;
}

static int ov05c10_cci_update_pbits(struct ov05c10 *ov05c10, u32 reg, u64 mask,
				    u64 val, int *err)
{
	int ret;

	ret = ov05c10_switch_page(ov05c10, reg, err);
	if (ret)
		return ret;

	return cci_update_bits(ov05c10->regmap, reg, mask, val, err);
}

static int ov05c10_update_vblank(struct ov05c10 *ov05c10, u32 vblank)
{
	const struct ov05c10_mode *mode = ov05c10->cur_mode;
	u64 vts;
	u32 val;
	int ret = 0;

	val = mode->height + vblank;
	ov05c10_reg_read(ov05c10, OV05C10_REG_TIMING_VTS, &vts, &ret);
	if (ret)
		goto out;

	val = (val > vts) ? val - vts : 0;
	ov05c10_reg_write(ov05c10, OV05C10_REG_VTS, val, &ret);
out:
	return ret;
}

static int ov05c10_update_exposure(struct ov05c10 *ov05c10, u32 exposure)
{
	int ret = 0;

	ov05c10_reg_write(ov05c10, OV05C10_REG_EXPOSURE, exposure, &ret);

	return ret;
}

static int ov05c10_update_analog_gain(struct ov05c10 *ov05c10, u32 a_gain)
{
	int ret = 0;

	ov05c10_reg_write(ov05c10, OV05C10_REG_ANALOG_GAIN, a_gain, &ret);

	return ret;
}

static int ov05c10_update_digital_gain(struct ov05c10 *ov05c10, u32 d_gain)
{
	int ret = 0;

	ov05c10_reg_write(ov05c10, OV05C10_REG_DGTL_GAIN, d_gain, &ret);

	return ret;
}

static int ov05c10_enable_test_pattern(struct ov05c10 *ov05c10, u32 pattern)
{
	int ret = 0;

	if (pattern) {
		ov05c10_cci_update_pbits(ov05c10,
					 OV05C10_REG_TEST_PATTERN_CTL,
					 OV05C10_REG_TEST_PATTERN_CTL_COLOR_BAR,
					 1,
					 &ret);
		if (ret)
			goto out;
	}

	ov05c10_cci_update_pbits(ov05c10,
				 OV05C10_REG_TEST_PATTERN,
				 OV05C10_TEST_PATTERN_ENABLE,
				 pattern ? 1 : 0,
				 &ret);
	if (ret)
		goto out;

	ov05c10_reg_write(ov05c10, OV05C10_REG_TRIGGER,
			  OV05C_REG_TRIGGER_START, &ret);

out:
	return ret;
}

static int ov05c10_set_ctrl(struct v4l2_ctrl *ctrl)
{
	struct ov05c10 *ov05c10 = container_of(ctrl->handler,
					       struct ov05c10, ctrl_handler);
	int ret = 0;
	s64 max;

	/* Propagate change of current control to all related controls */
	if (ctrl->id == V4L2_CID_VBLANK) {
		s64 cur_exp = ov05c10->exposure->cur.val;

		/* Update max exposure while meeting expected vblanking */
		max = ov05c10->cur_mode->height + ctrl->val - OV05C10_EXPOSURE_MAX_MARGIN;
		cur_exp = clamp(cur_exp, ov05c10->exposure->minimum, max);
		ret = __v4l2_ctrl_modify_range(ov05c10->exposure,
					       ov05c10->exposure->minimum,
					       max, ov05c10->exposure->step,
					       cur_exp);
		if (ret)
			return ret;
	}

	/*
	 * Applying V4L2 control value only happens
	 * when power is up for streaming
	 */
	if (!pm_runtime_get_if_in_use(ov05c10->dev))
		return 0;

	switch (ctrl->id) {
	case V4L2_CID_ANALOGUE_GAIN:
		ret = ov05c10_update_analog_gain(ov05c10, ctrl->val);
		break;
	case V4L2_CID_DIGITAL_GAIN:
		ret = ov05c10_update_digital_gain(ov05c10, ctrl->val);
		break;
	case V4L2_CID_EXPOSURE:
		ret = ov05c10_update_exposure(ov05c10, ctrl->val);
		break;
	case V4L2_CID_VBLANK:
		ret = ov05c10_update_vblank(ov05c10, ctrl->val);
		break;
	case V4L2_CID_TEST_PATTERN:
		ret = ov05c10_enable_test_pattern(ov05c10, ctrl->val);
		break;
	case V4L2_CID_HFLIP:
	case V4L2_CID_VFLIP:
		ov05c10_cci_update_pbits(ov05c10, OV05C10_REG_FLIP,
					 OV05C10_FLIP_H | OV05C10_FLIP_V,
					 (ov05c10->hflip->val ? OV05C10_FLIP_H : 0) |
					 (ov05c10->vflip->val ? OV05C10_FLIP_V : 0),
					 &ret);
		break;
	default:
		ret = -ENOTTY;
		dev_err(ov05c10->dev,
			"ctrl(id:0x%x,val:0x%x) is not handled\n",
			ctrl->id, ctrl->val);
		break;
	}

	ov05c10_reg_write(ov05c10, OV05C10_REG_TRIGGER,
			  OV05C_REG_TRIGGER_START, &ret);

	pm_runtime_mark_last_busy(ov05c10->dev);
	pm_runtime_put_autosuspend(ov05c10->dev);

	return ret;
}

static const struct v4l2_ctrl_ops ov05c10_ctrl_ops = {
	.s_ctrl = ov05c10_set_ctrl,
};

/*
 * The flips move the readout start, so the Bayer order follows them
 * (measured: no flip BGGR, H GBRG, V GRBG, H+V RGGB).
 */
static u32 ov05c10_mbus_code(struct ov05c10 *ov05c10)
{
	static const u32 codes[2][2] = {
		/* [vflip][hflip] */
		{ MEDIA_BUS_FMT_SBGGR10_1X10, MEDIA_BUS_FMT_SGBRG10_1X10 },
		{ MEDIA_BUS_FMT_SGRBG10_1X10, MEDIA_BUS_FMT_SRGGB10_1X10 },
	};
	bool h = ov05c10->hflip && ov05c10->hflip->val;
	bool v = ov05c10->vflip && ov05c10->vflip->val;

	return codes[v][h];
}

static int ov05c10_enum_mbus_code(struct v4l2_subdev *sd,
				  struct v4l2_subdev_state *sd_state,
				  struct v4l2_subdev_mbus_code_enum *code)
{
	/* One Bayer order at a time, set by the flip controls */
	if (code->index > 0)
		return -EINVAL;

	code->code = ov05c10_mbus_code(to_ov05c10(sd));

	return 0;
}

static int ov05c10_enum_frame_size(struct v4l2_subdev *sd,
				   struct v4l2_subdev_state *sd_state,
				   struct v4l2_subdev_frame_size_enum *fse)
{
	if (fse->index >= ARRAY_SIZE(ov05c10_supported_modes))
		return -EINVAL;

	if (fse->code != ov05c10_mbus_code(to_ov05c10(sd)))
		return -EINVAL;

	fse->min_width = ov05c10_supported_modes[fse->index].width;
	fse->max_width = fse->min_width;
	fse->min_height = ov05c10_supported_modes[fse->index].height;
	fse->max_height = fse->min_height;

	return 0;
}

static int ov05c10_set_pad_format(struct v4l2_subdev *sd,
				  struct v4l2_subdev_state *sd_state,
				  struct v4l2_subdev_format *fmt)
{
	struct ov05c10 *ov05c10 = to_ov05c10(sd);
	struct v4l2_mbus_framefmt *framefmt;
	const struct ov05c10_mode *mode;
	s32 vblank_def;
	s32 vblank_min;
	s64 pixel_rate;
	s64 link_freq;
	s64 h_blank;

	mode = v4l2_find_nearest_size(ov05c10_supported_modes,
				      ARRAY_SIZE(ov05c10_supported_modes),
				      width, height,
				      fmt->format.width, fmt->format.height);

	fmt->format.width = mode->width;
	fmt->format.height = mode->height;
	fmt->format.code = ov05c10_mbus_code(ov05c10);
	fmt->format.field = V4L2_FIELD_NONE;
	fmt->format.colorspace = V4L2_COLORSPACE_RAW;

	framefmt = v4l2_subdev_state_get_format(sd_state, fmt->pad);
	*framefmt = fmt->format;

	if (fmt->which == V4L2_SUBDEV_FORMAT_ACTIVE) {
		__v4l2_ctrl_s_ctrl(ov05c10->link_freq, mode->link_freq_index);
		link_freq = ov05c10_link_freq_menu_items[mode->link_freq_index];
		pixel_rate = link_freq_to_pixel_rate(link_freq,
						     mode->lanes);
		__v4l2_ctrl_s_ctrl_int64(ov05c10->pixel_rate, pixel_rate);

		/* Update limits and set FPS to default */
		vblank_def = mode->vts_def - mode->height;
		vblank_min = mode->vts_min - mode->height;
		__v4l2_ctrl_modify_range(ov05c10->vblank, vblank_min,
					 OV05C10_VTS_MAX - mode->height,
					 1, vblank_def);
		__v4l2_ctrl_s_ctrl(ov05c10->vblank, vblank_def);
		h_blank = mode->ppl - mode->width;
		__v4l2_ctrl_modify_range(ov05c10->hblank, h_blank,
					 h_blank, 1, h_blank);

		ov05c10->cur_mode = mode;
	}

	return 0;
}

static int ov05c10_get_selection(struct v4l2_subdev *sd,
				 struct v4l2_subdev_state *sd_state,
				 struct v4l2_subdev_selection *sel)
{
	switch (sel->target) {
	case V4L2_SEL_TGT_CROP:
	case V4L2_SEL_TGT_CROP_DEFAULT:
	case V4L2_SEL_TGT_CROP_BOUNDS:
	case V4L2_SEL_TGT_NATIVE_SIZE:
		/* Only the full-array mode exists, no cropping. */
		sel->r.left = 0;
		sel->r.top = 0;
		sel->r.width = MODE_WIDTH;
		sel->r.height = MODE_HEIGHT;
		return 0;
	}

	return -EINVAL;
}

static int ov05c10_power_on(struct device *dev)
{
	struct v4l2_subdev *sd = dev_get_drvdata(dev);
	struct ov05c10 *ov05c10 = to_ov05c10(sd);
	int ret;

	ret = regulator_bulk_enable(ARRAY_SIZE(ov05c10_supply_names),
				    ov05c10->supplies);
	if (ret) {
		dev_err(dev, "failed to enable regulators: %d\n", ret);
		return ret;
	}

	ret = clk_prepare_enable(ov05c10->clk);
	if (ret) {
		dev_err(dev, "failed to enable clock %d\n", ret);
		regulator_bulk_disable(ARRAY_SIZE(ov05c10_supply_names),
				       ov05c10->supplies);
		return ret;
	}

	if (ov05c10->reset_gpio) {
		/*
		 * Windows (Acer A14-11M): rail on, 4 ms (regulator startup
		 * delay), reset released, 10 ms before the first access.
		 */
		usleep_range(1000, 1500);
		gpiod_set_value_cansleep(ov05c10->reset_gpio, 0);
		usleep_range(10000, 11000);
	} else if (ov05c10->enable_gpio) {
		gpiod_set_value_cansleep(ov05c10->enable_gpio, 0);
		usleep_range(10, 20);
		gpiod_set_value_cansleep(ov05c10->enable_gpio, 1);
		usleep_range(1000, 2000);
	}

	/* The sensor powers up on page 0, but don't rely on it. */
	ov05c10->cur_page = -1;

	return 0;
}

static int ov05c10_power_off(struct device *dev)
{
	struct v4l2_subdev *sd = dev_get_drvdata(dev);
	struct ov05c10 *ov05c10 = to_ov05c10(sd);

	gpiod_set_value_cansleep(ov05c10->reset_gpio, 1);
	gpiod_set_value_cansleep(ov05c10->enable_gpio, 0);
	usleep_range(10, 20);

	clk_disable_unprepare(ov05c10->clk);
	regulator_bulk_disable(ARRAY_SIZE(ov05c10_supply_names),
			       ov05c10->supplies);

	ov05c10->cur_page = -1;

	return 0;
}

static int ov05c10_enable_streams(struct v4l2_subdev *sd,
				  struct v4l2_subdev_state *state, u32 pad,
				  u64 streams_mask)
{
	struct ov05c10 *ov05c10 = to_ov05c10(sd);
	const struct ov05c10_reg_list *reg_list;
	int ret = 0;

	ret = pm_runtime_resume_and_get(ov05c10->dev);
	if (ret < 0)
		return ret;

	/* Apply default values of current mode */
	reg_list =  &ov05c10->cur_mode->reg_list;
	ov05c10_cci_multi_reg_pwrite(ov05c10, reg_list->regs,
				     reg_list->num_of_regs, &ret);
	if (ret) {
		dev_err(ov05c10->dev, "fail to set mode, ret: %d\n", ret);
		goto err_rpm_put;
	}

	/* Apply customized values from user */
	ret =  __v4l2_ctrl_handler_setup(ov05c10->sd.ctrl_handler);
	if (ret) {
		dev_err(ov05c10->dev, "failed to setup v4l2 handler %d\n", ret);
		goto err_rpm_put;
	}

	ov05c10_cci_multi_reg_pwrite(ov05c10, mode_OV05C10_stream_on_regs,
				     ARRAY_SIZE(mode_OV05C10_stream_on_regs), &ret);
	if (ret) {
		dev_err(ov05c10->dev, "fail to start the streaming\n");
		goto err_rpm_put;
	}

	/* The Bayer order follows the flips: no changes while streaming */
	__v4l2_ctrl_grab(ov05c10->hflip, true);
	__v4l2_ctrl_grab(ov05c10->vflip, true);

	return 0;

err_rpm_put:
	pm_runtime_put(ov05c10->dev);
	return ret;
}

static int ov05c10_disable_streams(struct v4l2_subdev *sd,
				   struct v4l2_subdev_state *state, u32 pad,
				   u64 streams_mask)
{
	struct ov05c10 *ov05c10 = to_ov05c10(sd);
	int ret = 0;

	ov05c10_cci_multi_reg_pwrite(ov05c10, mode_OV05C10_stream_off_regs,
				     ARRAY_SIZE(mode_OV05C10_stream_off_regs), &ret);
	if (ret)
		dev_err(ov05c10->dev, "fail to stop the streaming\n");

	__v4l2_ctrl_grab(ov05c10->hflip, false);
	__v4l2_ctrl_grab(ov05c10->vflip, false);

	pm_runtime_mark_last_busy(ov05c10->dev);
	pm_runtime_put_autosuspend(ov05c10->dev);

	return 0;
}

static int ov05c10_init_state(struct v4l2_subdev *sd,
			      struct v4l2_subdev_state *sd_state)
{
	struct v4l2_mbus_framefmt *frame_fmt;
	const struct v4l2_mbus_framefmt fmt = {
		.width = MODE_WIDTH,
		.height = MODE_HEIGHT,
		.code = ov05c10_mbus_code(to_ov05c10(sd)),
		.field = V4L2_FIELD_NONE,
		.colorspace = V4L2_COLORSPACE_RAW,
	};

	frame_fmt = v4l2_subdev_state_get_format(sd_state, 0);
	*frame_fmt = fmt;
	return 0;
}

static const struct v4l2_subdev_video_ops ov05c10_video_ops = {
	.s_stream = v4l2_subdev_s_stream_helper,
};

static const struct v4l2_subdev_pad_ops ov05c10_pad_ops = {
	.enum_mbus_code = ov05c10_enum_mbus_code,
	.get_fmt = v4l2_subdev_get_fmt,
	.set_fmt = ov05c10_set_pad_format,
	.get_selection = ov05c10_get_selection,
	.enum_frame_size = ov05c10_enum_frame_size,
	.enable_streams = ov05c10_enable_streams,
	.disable_streams = ov05c10_disable_streams,
};

static const struct v4l2_subdev_ops ov05c10_subdev_ops = {
	.video = &ov05c10_video_ops,
	.pad = &ov05c10_pad_ops,
};

static const struct media_entity_operations ov05c10_subdev_entity_ops = {
	.link_validate = v4l2_subdev_link_validate,
};

static const struct v4l2_subdev_internal_ops ov05c10_internal_ops = {
	.init_state = ov05c10_init_state,
};

static const char * const ov05c10_test_pattern_menu[] = {
	"Disabled",
	"Vertical Color Bar Type 1",
	"Vertical Color Bar Type 2",
	"Vertical Color Bar Type 3",
	"Vertical Color Bar Type 4"
};

static int ov05c10_init_controls(struct ov05c10 *ov05c10)
{
	struct v4l2_ctrl_handler *ctrl_hdlr = &ov05c10->ctrl_handler;
	const struct ov05c10_mode *mode = ov05c10->cur_mode;
	struct v4l2_fwnode_device_properties props;
	s64 pixel_rate_max;
	s64 exposure_max;
	s64 vblank_def;
	s64 vblank_min;
	s64 hblank;
	int ret;

	ret = v4l2_fwnode_device_parse(ov05c10->dev, &props);
	if (ret)
		return ret;

	ret = v4l2_ctrl_handler_init(ctrl_hdlr, 12);
	if (ret)
		return ret;

	ov05c10->link_freq =
		v4l2_ctrl_new_int_menu(ctrl_hdlr,
				       NULL,
				       V4L2_CID_LINK_FREQ,
				       __fls(ov05c10->link_freq_bitmap),
				       __ffs(ov05c10->link_freq_bitmap),
				       ov05c10_link_freq_menu_items);
	if (ov05c10->link_freq)
		ov05c10->link_freq->flags |= V4L2_CTRL_FLAG_READ_ONLY;

	pixel_rate_max =
		link_freq_to_pixel_rate(ov05c10_link_freq_menu_items[0],
					mode->lanes);
	ov05c10->pixel_rate = v4l2_ctrl_new_std(ctrl_hdlr, NULL,
						V4L2_CID_PIXEL_RATE,
						0, pixel_rate_max,
						1, pixel_rate_max);
	if (ov05c10->pixel_rate)
		ov05c10->pixel_rate->flags |= V4L2_CTRL_FLAG_READ_ONLY;

	vblank_def = mode->vts_def - mode->height;
	vblank_min = mode->vts_min - mode->height;
	ov05c10->vblank = v4l2_ctrl_new_std(ctrl_hdlr, &ov05c10_ctrl_ops,
					    V4L2_CID_VBLANK,
					    vblank_min,
					    OV05C10_VTS_MAX - mode->height,
					    1, vblank_def);

	hblank = mode->ppl - mode->width;
	ov05c10->hblank = v4l2_ctrl_new_std(ctrl_hdlr, NULL,
					    V4L2_CID_HBLANK,
					    hblank, hblank, 1, hblank);
	if (ov05c10->hblank)
		ov05c10->hblank->flags |= V4L2_CTRL_FLAG_READ_ONLY;

	exposure_max = mode->vts_def - OV05C10_EXPOSURE_MAX_MARGIN;
	ov05c10->exposure = v4l2_ctrl_new_std(ctrl_hdlr, &ov05c10_ctrl_ops,
					      V4L2_CID_EXPOSURE,
					      OV05C10_EXPOSURE_MIN,
					      exposure_max,
					      OV05C10_EXPOSURE_STEP,
					      exposure_max);

	v4l2_ctrl_new_std(ctrl_hdlr, &ov05c10_ctrl_ops, V4L2_CID_ANALOGUE_GAIN,
			  OV05C10_ANA_GAIN_MIN, OV05C10_ANA_GAIN_MAX,
			  OV05C10_ANA_GAIN_STEP, OV05C10_ANA_GAIN_DEFAULT);

	v4l2_ctrl_new_std(ctrl_hdlr, &ov05c10_ctrl_ops, V4L2_CID_DIGITAL_GAIN,
			  OV05C10_DGTL_GAIN_MIN, OV05C10_DGTL_GAIN_MAX,
			  OV05C10_DGTL_GAIN_STEP, OV05C10_DGTL_GAIN_DEFAULT);

	v4l2_ctrl_new_std_menu_items(ctrl_hdlr, &ov05c10_ctrl_ops,
				     V4L2_CID_TEST_PATTERN,
				     ARRAY_SIZE(ov05c10_test_pattern_menu) - 1,
				     0, 0, ov05c10_test_pattern_menu);

	/*
	 * Default: no flip. On the Acer Aspire 14 AI that is the upright
	 * picture (the module sits the other way round than on the AMD
	 * laptops the 0x03 init value was written for).
	 */
	ov05c10->hflip = v4l2_ctrl_new_std(ctrl_hdlr, &ov05c10_ctrl_ops,
					   V4L2_CID_HFLIP, 0, 1, 1, 0);
	ov05c10->vflip = v4l2_ctrl_new_std(ctrl_hdlr, &ov05c10_ctrl_ops,
					   V4L2_CID_VFLIP, 0, 1, 1, 0);
	if (ov05c10->hflip)
		ov05c10->hflip->flags |= V4L2_CTRL_FLAG_MODIFY_LAYOUT;
	if (ov05c10->vflip)
		ov05c10->vflip->flags |= V4L2_CTRL_FLAG_MODIFY_LAYOUT;
	v4l2_ctrl_cluster(2, &ov05c10->hflip);

	ret = v4l2_ctrl_new_fwnode_properties(ctrl_hdlr, &ov05c10_ctrl_ops,
					      &props);
	if (ret)
		goto err_hdl_free;

	if (ctrl_hdlr->error) {
		ret = ctrl_hdlr->error;
		dev_err(ov05c10->dev, "V4L2 control init failed (%d)\n", ret);
		goto err_hdl_free;
	}

	ov05c10->sd.ctrl_handler = ctrl_hdlr;

	return 0;

err_hdl_free:
	v4l2_ctrl_handler_free(ctrl_hdlr);

	return ret;
}

static int ov05c10_parse_endpoint(struct ov05c10 *ov05c10,
				  struct fwnode_handle *fwnode)
{
	struct v4l2_fwnode_endpoint bus_cfg = {
		.bus_type = V4L2_MBUS_CSI2_DPHY
	};
	struct device *dev = ov05c10->dev;
	struct fwnode_handle *ep;
	int ret;

	ep = fwnode_graph_get_next_endpoint(fwnode, NULL);
	if (!ep)
		return dev_err_probe(dev, -EPROBE_DEFER,
				     "waiting for fwnode graph endpoint\n");

	ret = v4l2_fwnode_endpoint_alloc_parse(ep, &bus_cfg);
	fwnode_handle_put(ep);
	if (ret)
		return ret;

	if (bus_cfg.bus.mipi_csi2.num_data_lanes != OV05C10_DATA_LANES) {
		dev_err(dev,
			"number of CSI2 data lanes %d is not supported\n",
			bus_cfg.bus.mipi_csi2.num_data_lanes);
		ret = -EINVAL;
		goto err_endpoint_free;
	}

	ret = v4l2_link_freq_to_bitmap(dev, bus_cfg.link_frequencies,
				       bus_cfg.nr_of_link_frequencies,
				       ov05c10_link_freq_menu_items,
				       ARRAY_SIZE(ov05c10_link_freq_menu_items),
				       &ov05c10->link_freq_bitmap);
	if (ret)
		dev_err(dev, "v4l2_link_freq_to_bitmap fail with %d\n", ret);
err_endpoint_free:
	v4l2_fwnode_endpoint_free(&bus_cfg);

	return ret;
}

static int ov05c10_get_pm_resources(struct ov05c10 *ov05c10)
{
	struct device *dev = ov05c10->dev;
	unsigned int i;

	/* DT: active-low reset, asserted until power-on. */
	ov05c10->reset_gpio = devm_gpiod_get_optional(dev, "reset",
						      GPIOD_OUT_HIGH);
	if (IS_ERR(ov05c10->reset_gpio))
		return dev_err_probe(dev, PTR_ERR(ov05c10->reset_gpio),
				     "failed to get reset gpio\n");

	/* AMD ISP platform: "enable" GPIO, held low until power-on. */
	if (!ov05c10->reset_gpio) {
		ov05c10->enable_gpio = devm_gpiod_get_optional(dev, "enable",
							       GPIOD_OUT_LOW);
		if (IS_ERR(ov05c10->enable_gpio))
			return dev_err_probe(dev,
					     PTR_ERR(ov05c10->enable_gpio),
					     "failed to get enable gpio\n");
	}

	for (i = 0; i < ARRAY_SIZE(ov05c10_supply_names); i++)
		ov05c10->supplies[i].supply = ov05c10_supply_names[i];

	/* Missing supplies resolve to dummy regulators. */
	return devm_regulator_bulk_get(dev, ARRAY_SIZE(ov05c10_supply_names),
				       ov05c10->supplies);
}

static int ov05c10_identify_module(struct ov05c10 *ov05c10)
{
	u64 val;
	int ret;

	ret = ov05c10_reg_read(ov05c10, OV05C10_REG_CHIP_ID, &val, NULL);
	if (ret)
		return dev_err_probe(ov05c10->dev, ret,
				     "failed to read chip id\n");

	if ((val >> OV05C10_CHIP_ID_SHIFT) != OV05C10_CHIP_ID)
		return dev_err_probe(ov05c10->dev, -ENXIO,
				     "chip id mismatch: 0x%08llx, expected 0x%04x....\n",
				     val, OV05C10_CHIP_ID);

	dev_info(ov05c10->dev, "OV05C10 chip id 0x%08llx\n", val);

	return 0;
}

static int ov05c10_probe(struct i2c_client *client)
{
	struct device *dev = &client->dev;
	struct ov05c10 *ov05c10;
	unsigned long clkfreq;
	int ret;

	ov05c10 = devm_kzalloc(dev, sizeof(*ov05c10), GFP_KERNEL);
	if (!ov05c10)
		return -ENOMEM;

	ov05c10->dev = dev;
	ov05c10->cur_mode = &ov05c10_supported_modes[0];
	ov05c10->cur_page = -1;
	ov05c10->page_ctrl_reg = OV05C10_REG_PAGE_CTL;

	/* DT: "clocks" + "assigned-clock-rates"; ACPI: "clock-frequency" */
	ov05c10->clk = devm_v4l2_sensor_clk_get(dev, NULL);
	if (IS_ERR(ov05c10->clk))
		return dev_err_probe(dev, PTR_ERR(ov05c10->clk),
				     "failed to get clk\n");

	/* The PLL settings in the register tables assume a 24 MHz MCLK. */
	clkfreq = clk_get_rate(ov05c10->clk);
	if (clkfreq != OV05C10_REF_CLK)
		return dev_err_probe(dev, -EINVAL,
				     "invalid clock freq %lu, %lu expected\n",
				     clkfreq, OV05C10_REF_CLK);

	ret = ov05c10_parse_endpoint(ov05c10, dev_fwnode(dev));
	if (ret)
		return dev_err_probe(dev, ret, "fail to parse endpoint\n");

	v4l2_i2c_subdev_init(&ov05c10->sd, client, &ov05c10_subdev_ops);

	ret = ov05c10_get_pm_resources(ov05c10);
	if (ret)
		return ret;

	ov05c10->regmap = devm_cci_regmap_init_i2c(client, 8);
	if (IS_ERR(ov05c10->regmap))
		return dev_err_probe(dev, PTR_ERR(ov05c10->regmap),
				     "fail to init cci\n");

	ret = ov05c10_power_on(dev);
	if (ret)
		return dev_err_probe(dev, ret, "failed to power on\n");

	ret = ov05c10_identify_module(ov05c10);
	if (ret)
		goto err_power_off;

	ret = ov05c10_init_controls(ov05c10);
	if (ret) {
		dev_err(dev, "fail to init ov05c10 ctl %d\n", ret);
		goto err_power_off;
	}

	ov05c10->sd.internal_ops = &ov05c10_internal_ops;
	ov05c10->sd.flags |= V4L2_SUBDEV_FL_HAS_DEVNODE;
	ov05c10->sd.entity.ops = &ov05c10_subdev_entity_ops;
	ov05c10->sd.entity.function = MEDIA_ENT_F_CAM_SENSOR;

	ov05c10->pad.flags = MEDIA_PAD_FL_SOURCE;

	ret = media_entity_pads_init(&ov05c10->sd.entity, OV05C10_NUM_OF_PADS,
				     &ov05c10->pad);
	if (ret) {
		dev_err(dev, "fail to init ov05c10 pads %d\n", ret);
		goto err_hdl_free;
	}

	/* set_fmt and enable_streams touch controls with the state lock held */
	ov05c10->sd.state_lock = ov05c10->ctrl_handler.lock;
	ret = v4l2_subdev_init_finalize(&ov05c10->sd);
	if (ret < 0) {
		dev_err(dev, "fail to finalize ov05c10 subdev init %d\n", ret);
		goto err_media_entity_cleanup;
	}

	/* The sensor is powered on: tell runtime PM, then let it idle. */
	pm_runtime_set_active(dev);
	pm_runtime_get_noresume(dev);
	pm_runtime_enable(dev);
	pm_runtime_set_autosuspend_delay(dev, 1000);
	pm_runtime_use_autosuspend(dev);

	ret = v4l2_async_register_subdev_sensor(&ov05c10->sd);
	if (ret) {
		dev_err(dev, "fail to register ov05c10 subdev %d\n", ret);
		goto err_pm;
	}

	pm_runtime_mark_last_busy(dev);
	pm_runtime_put_autosuspend(dev);

	return 0;

err_pm:
	pm_runtime_disable(dev);
	pm_runtime_set_suspended(dev);
	pm_runtime_put_noidle(dev);
	pm_runtime_dont_use_autosuspend(dev);
	v4l2_subdev_cleanup(&ov05c10->sd);
err_media_entity_cleanup:
	media_entity_cleanup(&ov05c10->sd.entity);
err_hdl_free:
	v4l2_ctrl_handler_free(ov05c10->sd.ctrl_handler);
err_power_off:
	ov05c10_power_off(dev);
	return ret;
}

static void ov05c10_remove(struct i2c_client *client)
{
	struct v4l2_subdev *sd = i2c_get_clientdata(client);
	struct ov05c10 *ov05c10 = to_ov05c10(sd);

	v4l2_async_unregister_subdev(sd);
	v4l2_subdev_cleanup(sd);
	media_entity_cleanup(&sd->entity);
	v4l2_ctrl_handler_free(ov05c10->sd.ctrl_handler);

	pm_runtime_disable(&client->dev);
	if (!pm_runtime_status_suspended(&client->dev))
		ov05c10_power_off(&client->dev);
	pm_runtime_set_suspended(&client->dev);
	pm_runtime_dont_use_autosuspend(&client->dev);
}

static DEFINE_RUNTIME_DEV_PM_OPS(ov05c10_pm_ops, ov05c10_power_off,
				 ov05c10_power_on, NULL);

static const struct i2c_device_id ov05c10_i2c_ids[] = {
	{ "ov05c10" },
	{ }
};
MODULE_DEVICE_TABLE(i2c, ov05c10_i2c_ids);

static const struct of_device_id ov05c10_of_match[] = {
	{ .compatible = "ovti,ov05c10" },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(of, ov05c10_of_match);

static struct i2c_driver ov05c10_i2c_driver = {
	.driver = {
		.name = DRV_NAME,
		.pm = pm_ptr(&ov05c10_pm_ops),
		.of_match_table = ov05c10_of_match,
	},
	.id_table = ov05c10_i2c_ids,
	.probe = ov05c10_probe,
	.remove = ov05c10_remove,
};

module_i2c_driver(ov05c10_i2c_driver);

MODULE_AUTHOR("Pratap Nirujogi <pratap.nirujogi@amd.com>");
MODULE_AUTHOR("Venkata Narendra Kumar Gutta <vengutta@amd.com>");
MODULE_AUTHOR("Bin Du <bin.du@amd.com>");
MODULE_DESCRIPTION("OmniVision OV05C10 sensor driver");
MODULE_LICENSE("GPL");
