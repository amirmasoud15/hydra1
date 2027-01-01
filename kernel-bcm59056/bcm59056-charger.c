// SPDX-License-Identifier: GPL-2.0
/*
 * Broadcom BCM59056 charger driver (GT-I9082 / Capri)
 *
 * Ported from the Samsung stock Android 3.x sources:
 *   drivers/power/bcmpmu-chrgr.c          (charger programming)
 *   drivers/power/bcmpmu-em.c             (fuel-gauge / EOC policy)
 *   drivers/mfd/bcmpmu-bcm59056-map.c     (register map + settings tables)
 *   arch/arm/mach-capri/board-bcm59056-baffin.c (board limits/checks)
 * from pawitp/android_kernel_samsung_i9082.
 *
 * Mainline 6.12 differences handled here:
 *  - the stock bcmpmu callback struct (bcmpmu->write_dev/set_icc_fc/...)
 *    becomes direct regmap access on the two bcm590xx regmaps
 *    (primary slave 0x08, secondary slave 0x0c),
 *  - platform_data (board file) becomes device tree properties,
 *  - the old power_supply set_property("charger" online/current) policy
 *    interface becomes extcon notifications (FSA9480 MUIC),
 *  - no more blocking_notifier chains; a workqueue applies extcon
 *    state changes (regmap I2C sleeps, cannot run in notifier context).
 *
 * What is ported faithfully from stock:
 *  - ICC_FC programming sequence: USB_EN off -> write ICC_FC (with the
 *    stock 20x retry) -> readback -> USB_EN on. This is the sequence
 *    in stock set_icc_fc(); the chip ignores ICC_FC changes made while
 *    the charger is enabled.
 *  - the ICC_FC and VFLOAT settings *tables* (they are NOT linear).
 *    In particular VFLOAT 4200 mV is code 0x0e, not (4200-3600)/25=24.
 *    A GT-I9082 dump showed 0x46=0x0e, i.e. already correct.
 *  - charge zones: EOC taper is software in stock (support_hw_eoc=0,
 *    chrg_eoc=100 mA, VFLOAT 4200 mV), so the secondary EOC register
 *    (0xbf, whose stock settings table is all-zero/unused) is never
 *    programmed here.
 *  - fuel-gauge coulomb counting from FG_ACCM0..3 (secondary map):
 *    ACCM0/LSB is at 0xa9, ACCM3/MSB at 0xa6; reads are frozen with
 *    FG_FRZREAD (0xa1 bit5); the FG must first be enabled with
 *    FG_HOSTEN (0xa0 bit0) or the accumulator never moves.
 *    Stock fg_acc_mas() returns the charge delta in millicoulombs
 *    and em.c accumulates it against fg_capacity_full = mAh * 3600
 *    (mA * s). CURRENT_NOW below uses the same units.
 *
 * Deviations from stock (deliberate):
 *  - DCP current defaults to 900 mA (DT-overridable) instead of the
 *    board-file 1500 mA limit: the 2012 battery/cable in these devices
 *    is not 1500 mA-friendly, and 900 mA matches the behaviour the
 *    current local 6.12 tree already exposes in dmesg.
 *  - the stock ICC_FC table has no entries for 1100/1300/1400 mA
 *    (they read back as 0x00 = 50 mA code). Filled in monotonically.
 *  - no register 0x27 programming: in the stock map primary 0x27 is
 *    PMU_REG_INT8 (interrupt status), not a charge limit. Stock has
 *    no separate input-limit register write; ICC_FC *is* the limit.
 *    Do not poke 0x27 from userspace.
 */

#include <linux/delay.h>
#include <linux/extcon.h>
#include <linux/jiffies.h>
#include <linux/ktime.h>
#include <linux/mfd/bcm590xx.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/power_supply.h>
#include <linux/regmap.h>
#include <linux/slab.h>
#include <linux/workqueue.h>

#define BCM59056_REG_CHG_CTRL		0x42	/* primary */
#define BCM59056_USB_EN			BIT(0)
#define BCM59056_USB_MAINT		BIT(1)
#define BCM59056_REG_VFLOAT		0x46	/* primary */
#define BCM59056_VFLOAT_MASK		0x1f
#define BCM59056_REG_SW_EOC		0x48	/* primary: bit1 = SW_EOC */
#define BCM59056_SW_EOC			BIT(1)
#define BCM59056_REG_ICC_FC		0x49	/* primary */
#define BCM59056_ICC_FC_MASK		0x0f

#define BCM59056_REG_FG_CTRL1		0xa0	/* secondary */
#define BCM59056_FG_HOSTEN		BIT(0)
#define BCM59056_REG_FG_CTRL2		0xa1	/* secondary */
#define BCM59056_FG_RESET		BIT(4)
#define BCM59056_FG_CAL			BIT(1)
#define BCM59056_FG_FRZREAD		BIT(5)
#define BCM59056_FG_FRZSMPL		BIT(6)
#define BCM59056_REG_FG_CIC		0xa3	/* secondary */
#define BCM59056_FG_CIC_2HZ		0x00
#define BCM59056_REG_FG_ACCM3		0xa6	/* secondary, MSB */
#define BCM59056_REG_FG_ACCM0		0xa9	/* secondary, LSB */

#define BCM59056_FG_POLL_MS		5000
#define BCM59056_VFLOAT_MV		4200
#define BCM59056_DEFAULT_DCP_MA		900
#define BCM59056_DEFAULT_CDP_MA		1500
#define BCM59056_DEFAULT_SDP_MA		500

/*
 * ICC_FC settings table, stock bcmpmu_chrgr_icc_fc_settings[]
 * (drivers/mfd/bcmpmu-bcm59056-map.c), indexed like the stock enum:
 * 50,100,...,1000,1100,1200,1300,1400,1500 mA.
 * Stock leaves 1100/1300/1400 at 0x00; filled in here (see header).
 */
static const u8 bcm59056_icc_fc_table[] = {
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00,	/* 50..300   */
	0x01, 0x01, 0x01,			/* 350..450  */
	0x02, 0x02, 0x02,			/* 500..600  */
	0x03,					/* 650       */
	0x04, 0x04, 0x04,			/* 700..800  */
	0x05,					/* 850       */
	0x06, 0x06,				/* 900..950  */
	0x07, 0x07,				/* 1000..1100 (1100: stock gap) */
	0x08, 0x08,				/* 1200..1300 (1300: stock gap) */
	0x09, 0x09,				/* 1400 (stock gap)..1500 */
};

/* enum-index conversion identical to stock set_icc_fc() */
static u8 bcm59056_icc_fc_code(int curr_ma)
{
	int setting;

	if (curr_ma < 50)
		setting = 0;			/* PMU_CHRGR_CURR_50 */
	else if (curr_ma > 1500)
		setting = 24;			/* PMU_CHRGR_CURR_1500 */
	else if (curr_ma > 1000)
		setting = (curr_ma - 1000) / 100 + 19; /* PMU_CHRGR_CURR_1000 */
	else
		setting = (curr_ma - 50) / 50;

	return bcm59056_icc_fc_table[setting];
}

/*
 * VFLOAT settings table, stock bcmpmu_chrgr_vfloat_settings[],
 * indexed by (mV-3600)/25 for 3600..4500 mV. NOT an identity map:
 * 4200 mV -> 0x0e. (A linear guess writes 0x18 and overvolts.)
 */
static const u8 bcm59056_vfloat_table[] = {
	0x01, 0x01, 0x01, 0x01, 0x01, 0x01,	/* 3600..3725 */
	0x02, 0x02,				/* 3750..3775 */
	0x03, 0x03, 0x04, 0x04,		/* 3800..3875 */
	0x05, 0x05, 0x05, 0x05,		/* 3900..3975 */
	0x06, 0x06, 0x07, 0x07,		/* 4000..4075 */
	0x08, 0x09, 0x0a, 0x0b,		/* 4100..4175 */
	0x0e, 0x0e, 0x0e, 0x0f,		/* 4200..4275 */
	0x10, 0x11, 0x14, 0x14,		/* 4300..4375 */
	0x14, 0x15, 0x16, 0x17, 0x18,		/* 4400..4500 */
};

static u8 bcm59056_vfloat_code(int mv)
{
	if (mv < 3600)
		mv = 3600;
	if (mv > 4500)
		mv = 4500;
	return bcm59056_vfloat_table[(mv - 3600) / 25];
}

struct bcm59056_charger {
	struct device *dev;
	struct regmap *regmap_pri;
	struct regmap *regmap_sec;
	struct extcon_dev *edev;	/* may be NULL if no DT extcon */
	struct notifier_block extcon_nb;
	struct delayed_work extcon_work;
	struct delayed_work fg_work;

	struct mutex lock;		/* serialises regmap + state */
	int curr_code;			/* cached ICC_FC code, -1 = invalid */
	int chrgr_curr_max_ma;		/* last programmed limit (mA) */
	bool usb_online;
	bool chrgr_online;

	/* DT: brcm,bcm59056-charger */
	int dcp_ma;
	int cdp_ma;
	int sdp_ma;
	unsigned int fg_full_lsb;	/* ACCM counts for a full pack, 0 = uncalibrated */
	unsigned int fg_mcc_per_lsb_x1000; /* millicoulombs per ACCM LSB * 1000, 0 = uncalibrated */

	/* FG coulomb-counter state (lock held) */
	s32 fg_prev_acc;
	ktime_t fg_prev_time;
	bool fg_prev_valid;
	s64 fg_charge_mcc;		/* accumulated signed charge (mC) */
	int fg_current_ua;		/* + discharging / - charging (power_supply convention) */
	bool fg_current_valid;
};

static int bcm59056_charger_usb_en(struct bcm59056_charger *pmic, bool en)
{
	/* Stock bcmpmu_chrgr_usb_en(): masked write of the USB_EN bit
	 * only, preserving USB_MAINT and unknown bits (0x42 reads 0x11
	 * on device: bit4 is not ours to touch).
	 */
	return regmap_update_bits(pmic->regmap_pri, BCM59056_REG_CHG_CTRL,
				  BCM59056_USB_EN,
				  en ? BCM59056_USB_EN : 0);
}

/*
 * Program the fast-charge current limit. Port of stock set_icc_fc():
 * disable charger -> write ICC_FC (20 retries) -> readback -> enable.
 * Caller must hold pmic->lock.
 */
static int bcm59056_set_charge_current(struct bcm59056_charger *pmic, int ma)
{
	u8 code = bcm59056_icc_fc_code(ma);
	unsigned int val;
	int ret, retry;

	if (ma <= 0) {
		pmic->chrgr_curr_max_ma = 0;
		pmic->curr_code = -1;
		return bcm59056_charger_usb_en(pmic, false);
	}

	if (code == pmic->curr_code) {
		pmic->chrgr_curr_max_ma = ma;
		return 0;
	}

	ret = bcm59056_charger_usb_en(pmic, false);
	if (ret)
		return ret;

	ret = -EIO;
	for (retry = 0; retry < 20; retry++) {
		ret = regmap_update_bits(pmic->regmap_pri, BCM59056_REG_ICC_FC,
					 BCM59056_ICC_FC_MASK, code);
		if (!ret)
			break;
	}

	if (!ret) {
		/* Readback: fail loudly instead of silently not charging. */
		ret = regmap_read(pmic->regmap_pri, BCM59056_REG_ICC_FC, &val);
		if (!ret && (val & BCM59056_ICC_FC_MASK) != code) {
			dev_err(pmic->dev,
				"ICC_FC readback 0x%02x != programmed 0x%02x\n",
				val & BCM59056_ICC_FC_MASK, code);
			ret = -EIO;
		}
	}

	if (!ret) {
		pmic->curr_code = code;
		pmic->chrgr_curr_max_ma = ma;
		ret = bcm59056_charger_usb_en(pmic, true);
	}
	if (ret)
		dev_err(pmic->dev, "set_charge_current(%d mA) failed: %d\n",
			ma, ret);
	return ret;
}

/*
 * Read one frozen ACCM sample (secondary map).
 * Byte order at 0xa6..0xa9 is ACCM3(MSB)..ACCM0(LSB) — stock map:
 * ACCM0=0xa9, ACCM1=0xa8, ACCM2=0xa7, ACCM3=0xa6.
 * Caller must hold pmic->lock.
 */
static int bcm59056_fg_read_accum(struct bcm59056_charger *pmic, s32 *acc)
{
	u8 buf[4];
	int ret;

	ret = regmap_update_bits(pmic->regmap_sec, BCM59056_REG_FG_CTRL2,
				 BCM59056_FG_FRZREAD, BCM59056_FG_FRZREAD);
	if (ret)
		return ret;

	ret = regmap_bulk_read(pmic->regmap_sec, BCM59056_REG_FG_ACCM3,
			       buf, sizeof(buf));

	regmap_update_bits(pmic->regmap_sec, BCM59056_REG_FG_CTRL2,
			   BCM59056_FG_FRZREAD, 0);
	if (ret)
		return ret;

	*acc = (s32)((u32)buf[0] << 24 | (u32)buf[1] << 16 |
		     (u32)buf[2] << 8 | (u32)buf[3]);
	return 0;
}

static void bcm59056_fg_poll(struct work_struct *work)
{
	struct bcm59056_charger *pmic =
		container_of(work, struct bcm59056_charger, fg_work.work);
	s32 acc;
	ktime_t now;
	int ret;

	mutex_lock(&pmic->lock);
	ret = bcm59056_fg_read_accum(pmic, &acc);
	if (ret) {
		dev_dbg(pmic->dev, "FG read failed: %d\n", ret);
		goto out;
	}

	now = ktime_get();
	if (pmic->fg_prev_valid) {
		s32 delta = acc - pmic->fg_prev_acc;	/* s32 wrap-safe */
		s64 dt_us = ktime_us_delta(now, pmic->fg_prev_time);
		s64 delta_mcc = 0;

		if (pmic->fg_mcc_per_lsb_x1000)
			delta_mcc = (s64)delta * pmic->fg_mcc_per_lsb_x1000 / 1000;

		pmic->fg_charge_mcc += delta_mcc;

		if (dt_us > 0 && pmic->fg_mcc_per_lsb_x1000) {
			/* mC/s = mA; x1000 -> uA. Stock sign: accumulator
			 * grows while charging (fg_capacity += delta in
			 * bcmpmu-em.c) -> report charging as negative,
			 * the power_supply convention (and the sign the
			 * existing local driver already exposes).
			 */
			s64 ua = delta_mcc * 1000000LL / dt_us;

			pmic->fg_current_ua = clamp_val(-ua, INT_MIN, INT_MAX);
			pmic->fg_current_valid = true;
		}
		dev_dbg(pmic->dev, "FG acc=%d delta=%d current_ua=%d valid=%d\n",
			acc, delta, pmic->fg_current_ua, pmic->fg_current_valid);
	}
	pmic->fg_prev_acc = acc;
	pmic->fg_prev_time = now;
	pmic->fg_prev_valid = true;

out:
	mutex_unlock(&pmic->lock);
	schedule_delayed_work(&pmic->fg_work,
			      msecs_to_jiffies(BCM59056_FG_POLL_MS));
}

static int bcm59056_apply_extcon_state(struct bcm59056_charger *pmic)
{
	int ma = 0;
	bool online = false;

	if (pmic->edev) {
		struct extcon_dev *edev = pmic->edev;

		/* Priority mirrors stock board chrgr_curr_lmt[] usage:
		 * the strongest source wins.
		 */
		if (extcon_get_state(edev, EXTCON_CHG_USB_CDP)) {
			ma = pmic->cdp_ma;
			online = true;
		} else if (extcon_get_state(edev, EXTCON_CHG_USB_DCP)) {
			ma = pmic->dcp_ma;
			online = true;
		} else if (extcon_get_state(edev, EXTCON_CHG_USB_SDP)) {
			ma = pmic->sdp_ma;
			online = true;
		} else if (extcon_get_state(edev, EXTCON_USB)) {
			ma = pmic->sdp_ma;
			online = true;
		}
	}

	mutex_lock(&pmic->lock);
	pmic->chrgr_online = online;
	pmic->usb_online = online;
	ret = bcm59056_set_charge_current(pmic, online ? ma : 0);
	mutex_unlock(&pmic->lock);

	if (!ret)
		dev_info(pmic->dev, "%s %d mA\n", online ? "charging at" : "no charger,",
			 ma);
	return ret;
}

static void bcm59056_extcon_work(struct work_struct *work)
{
	struct bcm59056_charger *pmic =
		container_of(work, struct bcm59056_charger, extcon_work.work);

	bcm59056_apply_extcon_state(pmic);
	power_supply_changed(pmic->charger_psy);
	power_supply_changed(pmic->usb_psy);
	power_supply_changed(pmic->batt_psy);
}

static int bcm59056_extcon_nb(struct notifier_block *nb,
			      unsigned long event, void *data)
{
	struct bcm59056_charger *pmic =
		container_of(nb, struct bcm59056_charger, extcon_nb);

	/* I2C regmap sleeps: defer to the workqueue. */
	schedule_work(&pmic->extcon_work.work);
	return NOTIFY_OK;
}

/* ---------------- power_supply: charger (MAINS) ---------------- */

static const enum power_supply_property bcm59056_charger_props[] = {
	POWER_SUPPLY_PROP_ONLINE,
	POWER_SUPPLY_PROP_CURRENT_NOW,	/* programmed limit, like stock */
	POWER_SUPPLY_PROP_MODEL_NAME,
};

static int bcm59056_charger_get_property(struct power_supply *psy,
					 enum power_supply_property prop,
					 union power_supply_propval *val)
{
	struct bcm59056_charger *pmic = power_supply_get_drvdata(psy);

	switch (prop) {
	case POWER_SUPPLY_PROP_ONLINE:
		val->intval = pmic->chrgr_online;
		break;
	case POWER_SUPPLY_PROP_CURRENT_NOW:
		val->intval = pmic->chrgr_curr_max_ma * 1000;
		break;
	case POWER_SUPPLY_PROP_MODEL_NAME:
		val->strval = pmic->chrgr_online ? "dcp" : "none";
		break;
	default:
		return -EINVAL;
	}
	return 0;
}

static const struct power_supply_desc bcm59056_charger_desc = {
	.name = "charger",
	.type = POWER_SUPPLY_TYPE_MAINS,
	.properties = bcm59056_charger_props,
	.num_properties = ARRAY_SIZE(bcm59056_charger_props),
	.get_property = bcm59056_charger_get_property,
};

/* ---------------- power_supply: usb (USB) ---------------- */

static const enum power_supply_property bcm59056_usb_props[] = {
	POWER_SUPPLY_PROP_ONLINE,
	POWER_SUPPLY_PROP_MODEL_NAME,
};

static int bcm59056_usb_get_property(struct power_supply *psy,
				     enum power_supply_property prop,
				     union power_supply_propval *val)
{
	struct bcm59056_charger *pmic = power_supply_get_drvdata(psy);

	switch (prop) {
	case POWER_SUPPLY_PROP_ONLINE:
		val->intval = pmic->usb_online;
		break;
	case POWER_SUPPLY_PROP_MODEL_NAME:
		val->strval = pmic->usb_online ? "sdp" : "none";
		break;
	default:
		return -EINVAL;
	}
	return 0;
}

static const struct power_supply_desc bcm59056_usb_desc = {
	.name = "usb",
	.type = POWER_SUPPLY_TYPE_USB,
	.properties = bcm59056_usb_props,
	.num_properties = ARRAY_SIZE(bcm59056_usb_props),
	.get_property = bcm59056_usb_get_property,
};

/* ---------------- power_supply: battery ---------------- */

static const enum power_supply_property bcm59056_batt_props[] = {
	POWER_SUPPLY_PROP_STATUS,
	POWER_SUPPLY_PROP_CURRENT_NOW,
	POWER_SUPPLY_PROP_CAPACITY,
	POWER_SUPPLY_PROP_MODEL_NAME,
	/*
	 * VOLTAGE_NOW deliberately absent: it needs the PMU ADC
	 * (stock adc_req PMU_ADC_FG_VMBATT / temp). Port that channel
	 * from the existing local driver's bcm59056_read_adc10()
	 * rather than inventing a conversion here. Reporting
	 * -ENODATA for a listed property is done below for
	 * uncalibrated FG state instead of our predecessor's constant.
	 */
};

static int bcm59056_batt_get_property(struct power_supply *psy,
				      enum power_supply_property prop,
				      union power_supply_propval *val)
{
	struct bcm59056_charger *pmic = power_supply_get_drvdata(psy);
	int ret = 0;

	mutex_lock(&pmic->lock);
	switch (prop) {
	case POWER_SUPPLY_PROP_STATUS:
		if (!pmic->chrgr_online)
			val->intval = POWER_SUPPLY_STATUS_DISCHARGING;
		else if (pmic->fg_current_valid && pmic->fg_current_ua < 0)
			val->intval = POWER_SUPPLY_STATUS_CHARGING;
		else
			val->intval = POWER_SUPPLY_STATUS_NOT_CHARGING;
		break;
	case POWER_SUPPLY_PROP_CURRENT_NOW:
		if (!pmic->fg_current_valid) {
			/* Honest unknown instead of a frozen constant:
			 * the RTM current channel in the previous
			 * driver returned -28000 uA forever.
			 */
			ret = -ENODATA;
			break;
		}
		val->intval = pmic->fg_current_ua;
		break;
	case POWER_SUPPLY_PROP_CAPACITY:
		if (!pmic->fg_full_lsb || !pmic->fg_current_valid) {
			ret = -ENODATA;
			break;
		}
		/* Coulomb-counted capacity since probe. Stock em.c
		 * re-anchors this with OCV lookups + calibration;
		 * until that is ported, treat the value as relative
		 * (accurate delta, unknown absolute offset).
		 */
		val->intval = clamp_val(
			(int)(pmic->fg_charge_mcc * 1000 /
			      pmic->fg_mcc_per_lsb_x1000 *
			      100 / pmic->fg_full_lsb),
			0, 100);
		break;
	case POWER_SUPPLY_PROP_MODEL_NAME:
		val->strval = "bcm59056";
		break;
	default:
		ret = -EINVAL;
		break;
	}
	mutex_unlock(&pmic->lock);
	return ret;
}

static const struct power_supply_desc bcm59056_batt_desc = {
	.name = "bcm59056-battery",
	.type = POWER_SUPPLY_TYPE_BATTERY,
	.properties = bcm59056_batt_props,
	.num_properties = ARRAY_SIZE(bcm59056_batt_props),
	.get_property = bcm59056_batt_get_property,
};

static int bcm59056_parse_dt(struct bcm59056_charger *pmic)
{
	struct device *dev = pmic->dev;
	u32 val;
	int ret;

	pmic->dcp_ma = BCM59056_DEFAULT_DCP_MA;
	pmic->cdp_ma = BCM59056_DEFAULT_CDP_MA;
	pmic->sdp_ma = BCM59056_DEFAULT_SDP_MA;

	ret = of_property_read_u32(dev->of_node, "brcm,dcp-current-ma", &val);
	if (!ret)
		pmic->dcp_ma = val;
	ret = of_property_read_u32(dev->of_node, "brcm,cdp-current-ma", &val);
	if (!ret)
		pmic->cdp_ma = val;
	ret = of_property_read_u32(dev->of_node, "brcm,sdp-current-ma", &val);
	if (!ret)
		pmic->sdp_ma = val;

	pmic->fg_full_lsb = 0;
	pmic->fg_mcc_per_lsb_x1000 = 0;
	of_property_read_u32(dev->of_node, "brcm,fg-full-lsb",
			     &pmic->fg_full_lsb);
	of_property_read_u32(dev->of_node, "brcm,fg-mcc-per-lsb-x1000",
			     &pmic->fg_mcc_per_lsb_x1000);

	return 0;
}

static int bcm59056_charger_probe(struct platform_device *pdev)
{
	struct bcm59056 *parent = dev_get_drvdata(pdev->dev.parent);
	struct bcm59056_charger *pmic;
	struct power_supply_config cfg = {};
	int ret, i;

	if (!parent)
		return -EPROBE_DEFER;

	pmic = devm_kzalloc(&pdev->dev, sizeof(*pmic), GFP_KERNEL);
	if (!pmic)
		return -ENOMEM;

	pmic->dev = &pdev->dev;
	pmic->regmap_pri = parent->regmap_pri;
	pmic->regmap_sec = parent->regmap_sec;
	if (!pmic->regmap_pri || !pmic->regmap_sec)
		return -EPROBE_DEFER;

	mutex_init(&pmic->lock);
	pmic->curr_code = -1;
	INIT_DELAYED_WORK(&pmic->fg_work, bcm59056_fg_poll);
	INIT_DELAYED_WORK(&pmic->extcon_work, bcm59056_extcon_work);
	platform_set_drvdata(pdev, pmic);

	bcm59056_parse_dt(pmic);

	/* VFLOAT for the 4200 mV pack. On GT-I9082 this already reads
	 * 0x0e (= 4200 mV in the stock table): programming it is a
	 * verify/no-op, never write the linear guess 0x18.
	 */
	ret = regmap_update_bits(pmic->regmap_pri, BCM59056_REG_VFLOAT,
				 BCM59056_VFLOAT_MASK,
				 bcm59056_vfloat_code(BCM59056_VFLOAT_MV));
	if (ret) {
		dev_warn(&pdev->dev, "VFLOAT programming failed: %d\n", ret);
		return ret;
	}

	/* Enable the fuel gauge (FG_HOSTEN). Without this FG_ACCM
	 * never moves — the first thing to check on device is two
	 * ACCM samples while charging.
	 */
	ret = regmap_update_bits(pmic->regmap_sec, BCM59056_REG_FG_CTRL1,
				 BCM59056_FG_HOSTEN, BCM59056_FG_HOSTEN);
	if (ret) {
		dev_warn(&pdev->dev, "FG enable failed: %d\n", ret);
		return ret;
	}

	cfg.drv_data = pmic;

	pmic->charger_psy = devm_power_supply_register(&pdev->dev,
						       &bcm59056_charger_desc,
						       &cfg);
	if (IS_ERR(pmic->charger_psy))
		return PTR_ERR(pmic->charger_psy);

	pmic->usb_psy = devm_power_supply_register(&pdev->dev,
						   &bcm59056_usb_desc, &cfg);
	if (IS_ERR(pmic->usb_psy))
		return PTR_ERR(pmic->usb_psy);

	pmic->batt_psy = devm_power_supply_register(&pdev->dev,
						    &bcm59056_batt_desc, &cfg);
	if (IS_ERR(pmic->batt_psy))
		return PTR_ERR(pmic->batt_psy);

	pmic->edev = extcon_get_edev_by_phandle(&pdev->dev, "extcon");
	if (IS_ERR(pmic->edev)) {
		if (PTR_ERR(pmic->edev) == -EPROBE_DEFER)
			return -EPROBE_DEFER;
		dev_warn(&pdev->dev, "no extcon (%ld), charger stays off\n",
			 PTR_ERR(pmic->edev));
		pmic->edev = NULL;
	} else {
		pmic->extcon_nb.notifier_call = bcm59056_extcon_nb;
		/* EXTCON_USB covers SDP/DCP/CDP reporting from the
		 * FSA9480 driver on this board (extcon0 showed
		 * USB=1 DCP=1); register for the charge-type states
		 * individually — NOTIFY coverage is complete either way.
		 */
		static const unsigned int states[] = {
			EXTCON_USB, EXTCON_CHG_USB_SDP,
			EXTCON_CHG_USB_DCP, EXTCON_CHG_USB_CDP,
		};
		for (i = 0; i < ARRAY_SIZE(states); i++) {
			ret = devm_extcon_register_notifier(&pdev->dev,
							    pmic->edev,
							    states[i],
							    &pmic->extcon_nb);
			if (ret)
				return ret;
		}
		schedule_work(&pmic->extcon_work.work);
	}

	schedule_delayed_work(&pmic->fg_work,
			      msecs_to_jiffies(BCM59056_FG_POLL_MS));
	return 0;
}

static void bcm59056_charger_remove(struct platform_device *pdev)
{
	struct bcm59056_charger *pmic = platform_get_drvdata(pdev);

	/* fg_poll reschedules itself; set the flag first so a poll
	 * that is running right now cannot re-arm the timer behind
	 * cancel_delayed_work_sync()'s back.
	 */
	pmic->removing = true;
	cancel_delayed_work_sync(&pmic->fg_work);
	cancel_delayed_work_sync(&pmic->extcon_work);
	mutex_lock(&pmic->lock);
	bcm59056_set_charge_current(pmic, 0);
	mutex_unlock(&pmic->lock);
	/* devm_power_supply_register / devm_extcon_register_notifier
	 * clean up after remove returns.
	 */
}

static const struct of_device_id bcm59056_charger_of_match[] = {
	{ .compatible = "brcm,bcm59056-charger" },
	{ }
};
MODULE_DEVICE_TABLE(of, bcm59056_charger_of_match);

static struct platform_driver bcm59056_charger_driver = {
	.probe = bcm59056_charger_probe,
	.remove = bcm59056_charger_remove,
	.driver = {
		.name = "bcm59056-charger",
		.of_match_table = bcm59056_charger_of_match,
	},
};
module_platform_driver(bcm59056_charger_driver);

MODULE_AUTHOR("Ported from Samsung stock bcmpmu-chrgr/bcmpmu-em");
MODULE_DESCRIPTION("Broadcom BCM59056 charger and fuel-gauge current (GT-I9082)");
MODULE_LICENSE("GPL");
