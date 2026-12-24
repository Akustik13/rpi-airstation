/* Battery: type, charge used, percent, average current and days left (fw 2.2; measured model fw 2.4).
 * Charge used is counted from the current model (batt_model.h) and kept in RTC backup registers
 * (BKP8/BKP9: survives resets) and in the settings flash page (survives a battery swap: the same
 * battery put back keeps its count; "new battery" sets it to 0). */
#include "batt.h"
#include "batt_model.h"
#include "power.h"
#include "health.h"
#include "main.h"

extern uint32_t LED_OnMs(void);
extern uint8_t  g_tx_cap;
uint8_t Chg_Load(uint32_t *uah);
uint8_t Chg_Save(uint32_t uah);

#define NC_PER_UAH  3600000ULL
#define BKP_CHG_MAGIC 0xA15EBA00UL
#define BKP_PU_MAGIC  0xBA770000UL   /* BKP10: magic | supply mV before the power loss (not yet answered) */
#define UAH_MASK      0x003FFFFFUL   /* flash slot: uAh in bits 0..21, supply / 10 mV in 22..31 (fw 2.3) */

static const struct { uint16_t cap_mah, min_mv, max_mv, vlow_mv, vcrit_mv; } k_type[BATT_TYPE_MAX + 1U] = {
    [BATT_CR2032]  = {  220U, 2000U, 3000U, 2300U, 2050U },
    [BATT_AAA_ALK] = { 1000U, 1800U, 3200U, 2100U, 1950U },
    [BATT_AA_ALK]  = { 2500U, 1800U, 3200U, 2100U, 1950U },
    [BATT_ER14250] = { 1200U, 3000U, 3600U, 3200U, 3000U },
    [BATT_ER14505] = { 2400U, 3000U, 3600U, 3200U, 3000U },
};
/* rest voltage -> percent, falling */
typedef struct { uint16_t mv; uint8_t pct; } Pt_t;
static const Pt_t k_cr2032[] = { {3000,100}, {2900,85}, {2850,70}, {2800,55}, {2750,40}, {2700,30},
                                 {2600,15}, {2500,8}, {2400,4}, {2200,1}, {2000,0} };
static const Pt_t k_alk2[]   = { {3200,100}, {3000,90}, {2800,70}, {2600,50}, {2450,35}, {2300,20},
                                 {2200,12}, {2100,6}, {2000,3}, {1800,0} };

static const uint16_t k_adv_code[BM_ADV_N] = BM_ADV_CODES;
static const uint16_t k_adv_nc[BM_ADV_N]   = BM_ADV_NC;
static const uint16_t k_heat_c[BM_HEAT_N]  = BM_HEAT_C;
static const uint16_t k_heat_ua[BM_HEAT_N] = BM_HEAT_UA;

/* y(x) piecewise linear between the points (x rising), flat outside them */
static uint32_t _lin(const uint16_t *xs, const uint16_t *ys, uint8_t n, uint16_t x)
{
    if (x <= xs[0]) return ys[0];
    for (uint8_t i = 1U; i < n; i++)
        if (x <= xs[i])
            return (uint32_t)((int32_t)ys[i - 1U] +
                              ((int32_t)ys[i] - (int32_t)ys[i - 1U]) * (int32_t)(x - xs[i - 1U]) / (int32_t)(xs[i] - xs[i - 1U]));
    return ys[n - 1U];
}

static uint64_t s_used_nc;
static uint32_t s_saved_uah;
static uint32_t s_t_last, s_stop_last, s_led_last, s_adv_ms;
static uint64_t s_hour_nc, s_boot_nc;
static uint32_t s_hour_t, s_boot_t;
static uint16_t s_avg_ua10;          /* hourly average, smoothed; 0 = none yet */
static uint8_t  s_hour_flag;
static uint16_t s_mv;               /* last supply voltage seen by Batt_Pct */
static uint16_t s_pu_v0, s_pu_v1;   /* powered up again (battery out and in): supply before / after; 0 = no */

static void _bkp(void)
{
    uint32_t u = (uint32_t)(s_used_nc / NC_PER_UAH);
    RTC->BKP8R = u;
    RTC->BKP9R = ~u ^ BKP_CHG_MAGIC;
}

void Batt_Init(void)
{
    uint32_t u = 0U, f = 0U;
    uint8_t in_flash = Chg_Load(&f);
    s_saved_uah = f & UAH_MASK;
    if ((RTC->BKP8R ^ RTC->BKP9R) == (0xFFFFFFFFUL ^ BKP_CHG_MAGIC)) {       /* reset, same battery */
        u = RTC->BKP8R;
        if ((RTC->BKP10R & 0xFFFF0000UL) == BKP_PU_MAGIC) {               /* power-up still unanswered */
            s_pu_v0 = (uint16_t)RTC->BKP10R;
            s_pu_v1 = (uint16_t)RTC->BKP11R;
        }
    } else {                                    /* power-up: battery taken out (maybe another one put in) */
        u = s_saved_uah;
        if (in_flash) {                         /* ask: new, the same, or a used one */
            s_pu_v0 = (uint16_t)((f >> 22) * 10U);
            s_pu_v1 = 1U;                       /* "not measured yet": set by the first Batt_Pct */
            if (!s_pu_v0) s_pu_v0 = 1U;         /* fw 2.2 slot: voltage unknown */
            RTC->BKP10R = BKP_PU_MAGIC | s_pu_v0;
            RTC->BKP11R = 0U;
        } else RTC->BKP10R = 0U;
    }
    s_used_nc = (uint64_t)u * NC_PER_UAH;
    s_t_last = s_hour_t = s_boot_t = HAL_GetTick();
    s_stop_last = g_pwr_stop_ms;
    s_led_last = LED_OnMs();
    s_hour_nc = s_boot_nc = s_used_nc;
    _bkp();
}

void Batt_ApplyType(AppCfg_t *c)
{
    if (c->batt_type == BATT_OWN || c->batt_type > BATT_TYPE_MAX) return;
    c->batt_min_mv = k_type[c->batt_type].min_mv;
    c->batt_max_mv = k_type[c->batt_type].max_mv;
    c->vlow_mv     = k_type[c->batt_type].vlow_mv;
    c->vcrit_mv    = k_type[c->batt_type].vcrit_mv;
}

static uint8_t _curve(const Pt_t *t, uint8_t n, uint16_t mv)
{
    if (mv >= t[0].mv) return t[0].pct;
    for (uint8_t i = 1U; i < n; i++)
        if (mv >= t[i].mv)
            return (uint8_t)(t[i].pct + ((uint32_t)(mv - t[i].mv) * (t[i - 1U].pct - t[i].pct)) / (t[i - 1U].mv - t[i].mv));
    return 0U;
}

uint16_t Batt_CapMah(void) { return g_cfg.batt_type <= BATT_TYPE_MAX ? k_type[g_cfg.batt_type].cap_mah : 0U; }
uint32_t Batt_UsedUah(void) { return (uint32_t)(s_used_nc / NC_PER_UAH); }

uint8_t Batt_Pct(uint16_t mv)
{
    if (mv) s_mv = mv;
    if (mv && s_pu_v1 == 1U) { s_pu_v1 = mv; RTC->BKP11R = mv; }
    switch (g_cfg.batt_type) {
    case BATT_CR2032:  return _curve(k_cr2032, sizeof(k_cr2032) / sizeof(k_cr2032[0]), mv);
    case BATT_AAA_ALK:
    case BATT_AA_ALK:  return _curve(k_alk2, sizeof(k_alk2) / sizeof(k_alk2[0]), mv);
    case BATT_ER14250:
    case BATT_ER14505: {
        uint32_t cap = (uint32_t)Batt_CapMah() * 1000U, used = Batt_UsedUah();
        uint8_t p = used >= cap ? 0U : (uint8_t)(100U - (used * 100U + cap - 1U) / cap);
        if (mv && mv < 3100U && p > 3U) p = 3U;          /* the voltage only drops at the very end */
        else if (mv && mv < 3300U && p > 10U) p = 10U;
        return p;
    }
    default:
        if (mv <= g_cfg.batt_min_mv) return 0U;
        if (mv >= g_cfg.batt_max_mv) return 100U;
        return (uint8_t)(((uint32_t)(mv - g_cfg.batt_min_mv) * 100U) / (g_cfg.batt_max_mv - g_cfg.batt_min_mv));
    }
}

/* LED current at the last supply voltage seen (unknown: as at 3.6 V) */
static uint32_t _led_ua(void)
{
    if (!s_mv) return BM_I_LED_UA;
    return s_mv > BM_LED_VF_MV ? (uint32_t)(s_mv - BM_LED_VF_MV) * BM_LED_UA_10MV / 10U : 0U;
}

void Batt_Tick(uint32_t now, uint8_t connected)
{
    uint32_t dt = now - s_t_last, ds = g_pwr_stop_ms - s_stop_last, led = LED_OnMs();
    if (ds > dt) ds = dt;
    uint64_t q = (uint64_t)ds * BM_I_STOP_NA / 1000U + (uint64_t)(dt - ds) * (connected ? BM_I_CONN_UA : BM_I_RUN_UA);
    if (!connected) {
        s_adv_ms += dt;
        uint32_t n = s_adv_ms / g_cfg.adv_interval_ms;
        s_adv_ms -= n * g_cfg.adv_interval_ms;
        uint8_t tx = g_cfg.tx_power < g_tx_cap ? g_cfg.tx_power : g_tx_cap;
        uint32_t qa = _lin(k_adv_code, k_adv_nc, BM_ADV_N, tx);
        if (Power_Smps()) qa = qa * 7U / 10U;     /* PPK2: 25.2 instead of 36.1 uC at +6 dBm */
        q += (uint64_t)n * qa;
    }
    q += (uint64_t)(led - s_led_last) * _led_ua();
    s_used_nc += q;
    s_t_last = now; s_stop_last = g_pwr_stop_ms; s_led_last = led;
    _bkp();

    if (now - s_hour_t >= 3600000UL) {         /* hourly average current: uAh in one hour = uA */
        uint64_t ua10 = (s_used_nc - s_hour_nc) * 10U / (now - s_hour_t);   /* nC / ms = uA; x10 */
        if (ua10 > 65535U) ua10 = 65535U;
        s_avg_ua10 = s_avg_ua10 ? (uint16_t)((s_avg_ua10 * 7U + ua10) / 8U) : (uint16_t)ua10;
        s_hour_nc = s_used_nc; s_hour_t = now; s_hour_flag = 1U;
    }
}

void Batt_Heater(uint16_t ms) { s_used_nc += (uint64_t)ms * _lin(k_heat_c, k_heat_ua, BM_HEAT_N, g_cfg.heater_temp_c); }

/* self-discharge of the battery as a current, 0.1 uA: capacity x 0.1 %/year */
static uint16_t _self_ua10(void)
{
    uint8_t t = g_cfg.batt_type;
    uint32_t pm = (t == BATT_AAA_ALK || t == BATT_AA_ALK) ? BM_SELF_ALK_PM : BM_SELF_LI_PM;
    return (uint16_t)((uint32_t)Batt_CapMah() * pm / 876U);     /* mAh x 1000 x pm / 1000 / 8760 h x 10 */
}

uint16_t Batt_AvgUa10(void)
{
    if (s_avg_ua10) return s_avg_ua10;
    uint32_t t = HAL_GetTick() - s_boot_t;
    if (t < 60000UL) return 0U;
    uint64_t a = (s_used_nc - s_boot_nc) * 10U / t;
    return a > 65535U ? 65535U : (uint16_t)a;
}

int32_t Batt_DaysLeft(void)
{
    uint16_t mv = s_mv;
    uint16_t cap = Batt_CapMah(), a = Batt_AvgUa10();
    if (!cap || !a) return -1;
    uint64_t left_uah;
    if (g_cfg.batt_type == BATT_ER14250 || g_cfg.batt_type == BATT_ER14505) {
        uint32_t used = Batt_UsedUah();
        left_uah = used >= (uint32_t)cap * 1000U ? 0U : (uint32_t)cap * 1000U - used;
        if (Batt_Pct(mv) <= 10U) left_uah = (uint64_t)cap * 1000U * Batt_Pct(mv) / 100U;
    } else {
        left_uah = (uint64_t)cap * 1000U * Batt_Pct(mv) / 100U;
    }
    return (int32_t)(left_uah * 10U / (a + _self_ua10()) / 24U);    /* uAh / uA = h; the battery also loses charge on its own */
}

uint8_t Batt_HourTick(void) { uint8_t f = s_hour_flag; s_hour_flag = 0U; return f; }

void Batt_Ack(void) { s_pu_v0 = s_pu_v1 = 0U; RTC->BKP10R = 0U; }
uint16_t Batt_PowerUpV0(void) { return s_pu_v0; }
uint16_t Batt_PowerUpV1(void) { return s_pu_v1 > 1U ? s_pu_v1 : 0U; }

/* a used battery put in: about pct % left */
void Batt_SetLeft(uint8_t pct)
{
    if (pct > 100U) pct = 100U;
    s_used_nc = (uint64_t)Batt_CapMah() * 10U * (100U - pct) * NC_PER_UAH;
    s_hour_nc = s_boot_nc = s_used_nc;
    s_avg_ua10 = 0U;
    s_hour_t = s_boot_t = HAL_GetTick();
    Batt_Ack();
    _bkp();
    (void)Batt_Save(1U);
}

void Batt_New(void)
{
    Batt_Ack();
    s_used_nc = s_hour_nc = s_boot_nc = 0U;
    s_avg_ua10 = 0U;
    s_hour_t = s_boot_t = HAL_GetTick();
    _bkp();
    (void)Batt_Save(1U);
}

/* flash: every 0.5 % of the capacity (at least 0.5 mAh), forced on "new battery" */
uint8_t Batt_Save(uint8_t force)
{
    uint32_t u = Batt_UsedUah(), step = (uint32_t)Batt_CapMah() * 5U;
    if (step < 500U) step = 500U;
    if (!force && u - s_saved_uah < step && u >= s_saved_uah) return 1U;
    if (Health_PowerState() == PWR_CRIT) return 0U;
    uint32_t mv10 = s_mv / 10U;
    if (mv10 > 1023U) mv10 = 1023U;
    if (!Chg_Save((u > UAH_MASK ? UAH_MASK : u) | (mv10 << 22))) return 0U;
    s_saved_uah = u;
    return 1U;
}
