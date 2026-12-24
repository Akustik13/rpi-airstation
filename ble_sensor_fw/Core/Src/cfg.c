/* Settings in the last user flash page below the BLE stack (SFSA = 0x08022000).
 * Flash writes while CPU2 runs follow AN5289 §4.7: own HSEM 2, announce erase
 * activity to CPU2 (only around an erase, fw 2.4), and only touch flash while CPU2
 * does not hold HSEM 7 or suspend flash operations (PESD). */
#include "cfg.h"
#include "led.h"
#include "main.h"
#include "power.h"
#include "shci.h"
#include "stm32wbxx_ll_hsem.h"
#include <string.h>
#include <stddef.h>

#define CFG_FLASH_ADDR   0x08021800UL           /* page 67, 2 KB */
#define CFG_FLASH_PAGE   ((CFG_FLASH_ADDR - FLASH_BASE) / FLASH_PAGE_SIZE)
#define CFG_MAGIC        0x33464341UL           /* "ACF3" */
#define CFG_MAGIC_V2     0x32464341UL           /* "ACF2": 32-byte v2 settings */
#define CFG_MAGIC_V1     0x31464341UL           /* "ACF1": 16-byte v1 settings */
#define SEM_FLASH        2U                     /* CFG_HW_FLASH_SEMID */
#define SEM_CPU2_BLOCK   7U                     /* CFG_HW_BLOCK_FLASH_REQ_BY_CPU2_SEMID */

extern uint8_t BLE_StackRunning(void);

typedef struct {
    uint32_t magic;
    AppCfg_t cfg;
    uint32_t sum;
} CfgRec_t;   /* 48 bytes = 6 double-words */

AppCfg_t g_cfg;

static uint32_t _sum(const CfgRec_t *r)
{
    const uint8_t *p = (const uint8_t *)r;
    uint32_t h = 2166136261UL;
    for (uint32_t i = 0U; i < offsetof(CfgRec_t, sum); i++) { h ^= p[i]; h *= 16777619UL; }
    return h;
}

void Cfg_Defaults(AppCfg_t *c)
{
    c->version         = CFG_VERSION;
    c->led_mode        = 1U;
    c->adv_interval_ms = 1000U;
    c->meas_period_s   = 30U;
    c->tx_power        = 0x1FU;
    c->conn_mode       = 1U;    /* always connectable: station / app can change settings */
    c->gas_enable      = 1U;
    c->conn_window_s   = 120U;
    c->batt_min_mv     = 2000U;
    c->batt_max_mv     = 3000U;
    c->heater_temp_c   = 300U;
    c->send_mask       = 0xFFFFU;
    memset(c->name, 0, sizeof(c->name));
    c->batt_low_pct    = 10U;
    c->log_period_min  = 10U;
    c->vlow_mv         = 2300U;
    c->vcrit_mv        = 2050U;
    c->low_mode        = LOW_GAS_OFF | LOW_SLOW | LOW_LED_OFF;
    c->vhyst_10mv      = 10U;
    c->profile         = CFG_PROF_OWN;
    c->batt_type       = 0U;
}

/* what each operating mode sets */
static const struct { uint16_t meas_s, adv_ms; uint8_t tx, led, gas, log_min; } k_prof[CFG_PROF_MAX + 1U] = {
    [CFG_PROF_FAST]    = {  10U,  1000U, 0x1FU, LED_MODE_MEAS, 1U, 10U },
    [CFG_PROF_NORMAL]  = {  60U,  2000U, 0x1FU, LED_MODE_WARN, 1U, 10U },
    [CFG_PROF_ECO]     = { 300U,  5000U, 0x19U, LED_MODE_WARN, 0U, 15U },
    [CFG_PROF_MAXLIFE] = { 600U, 10000U, 0x19U, LED_MODE_OFF,  0U, 30U },
};

void Cfg_ApplyProfile(AppCfg_t *c)
{
    if (c->profile == CFG_PROF_OWN || c->profile > CFG_PROF_MAX) return;
    c->meas_period_s   = k_prof[c->profile].meas_s;
    c->adv_interval_ms = k_prof[c->profile].adv_ms;
    c->tx_power        = k_prof[c->profile].tx;
    c->led_mode        = k_prof[c->profile].led;
    c->gas_enable      = k_prof[c->profile].gas;
    c->log_period_min  = k_prof[c->profile].log_min;
}

uint8_t Cfg_ProfileMatches(const AppCfg_t *c)
{
    if (c->profile == CFG_PROF_OWN || c->profile > CFG_PROF_MAX) return 0U;
    return c->meas_period_s == k_prof[c->profile].meas_s && c->adv_interval_ms == k_prof[c->profile].adv_ms &&
           c->tx_power == k_prof[c->profile].tx && c->led_mode == k_prof[c->profile].led &&
           c->gas_enable == k_prof[c->profile].gas && c->log_period_min == k_prof[c->profile].log_min;
}

#define CLAMP(v, lo, hi) do { if ((v) < (lo)) (v) = (lo); if ((v) > (hi)) (v) = (hi); } while (0)

void Cfg_Clamp(AppCfg_t *c)
{
    c->version = CFG_VERSION;
    if (c->led_mode > LED_MODE_MAX) c->led_mode = LED_MODE_MEAS;
    CLAMP(c->adv_interval_ms, 100U, 10000U);
    CLAMP(c->meas_period_s, 5U, 3600U);
    if (c->tx_power > 0x1FU) c->tx_power = 0x1FU;
    if (c->conn_mode > 1U) c->conn_mode = 0U;
    c->gas_enable = c->gas_enable ? 1U : 0U;
    CLAMP(c->conn_window_s, 10U, 255U);
    CLAMP(c->batt_min_mv, 1500U, 4500U);
    CLAMP(c->batt_max_mv, 1600U, 4600U);
    if (c->batt_max_mv <= c->batt_min_mv) c->batt_max_mv = (uint16_t)(c->batt_min_mv + 100U);
    CLAMP(c->heater_temp_c, 200U, 400U);
    c->name[CFG_NAME_MAX] = '\0';
    for (uint8_t i = 0U; i < CFG_NAME_MAX && c->name[i]; i++)      /* printable ASCII only */
        if ((uint8_t)c->name[i] < 0x20U || (uint8_t)c->name[i] > 0x7EU) c->name[i] = '_';
    for (uint8_t i = (uint8_t)strlen(c->name); i <= CFG_NAME_MAX; i++) c->name[i] = '\0';
    if (c->batt_low_pct > 100U) c->batt_low_pct = 10U;
    if (c->vlow_mv)  CLAMP(c->vlow_mv, 1800U, 4500U);
    if (c->vcrit_mv) CLAMP(c->vcrit_mv, 1750U, 4400U);
    if (c->vlow_mv && c->vcrit_mv && c->vcrit_mv >= c->vlow_mv) c->vcrit_mv = (uint16_t)(c->vlow_mv - 50U);
    c->low_mode &= 0x0FU;
    CLAMP(c->vhyst_10mv, 2U, 50U);
    if (c->profile > CFG_PROF_MAX) c->profile = CFG_PROF_OWN;
    if (c->batt_type > 5U) c->batt_type = 0U;
}

void Cfg_Load(void)
{
    const CfgRec_t *r = (const CfgRec_t *)CFG_FLASH_ADDR;
    if (r->magic == CFG_MAGIC && r->sum == _sum(r) && r->cfg.version == CFG_VERSION) {
        g_cfg = r->cfg;
        Cfg_Clamp(&g_cfg);
        return;
    }
    Cfg_Defaults(&g_cfg);
    const uint8_t *q = (const uint8_t *)CFG_FLASH_ADDR;
    {   /* v2 record: {magic, 32-byte cfg, FNV sum} - keep the old values, new fields default */
        uint32_t m2, s2, h2 = 2166136261UL;
        memcpy(&m2, q, 4); memcpy(&s2, q + 4 + CFG_V2_SIZE, 4);
        for (uint32_t i = 0U; i < 4U + CFG_V2_SIZE; i++) { h2 ^= q[i]; h2 *= 16777619UL; }
        if (m2 == CFG_MAGIC_V2 && s2 == h2 && q[4] == 2U) {
            memcpy(&g_cfg, q + 4, CFG_V2_SIZE);
            g_cfg.version = CFG_VERSION;
            Cfg_Clamp(&g_cfg);
            return;
        }
    }
    /* v1 record: {magic, 16-byte cfg, FNV sum} — keep the old values */
    const uint8_t *p = (const uint8_t *)CFG_FLASH_ADDR;
    uint32_t magic, sum, h = 2166136261UL;
    memcpy(&magic, p, 4); memcpy(&sum, p + 4 + CFG_V1_SIZE, 4);
    for (uint32_t i = 0U; i < 4U + CFG_V1_SIZE; i++) { h ^= p[i]; h *= 16777619UL; }
    if (magic == CFG_MAGIC_V1 && sum == h && p[4] == 1U) {
        memcpy(&g_cfg, p + 4, CFG_V1_SIZE);
        Cfg_Clamp(&g_cfg);
    }
}

/* Before an erase CPU2 opens flash access only from the end of its next radio event on, up to one
 * advertising interval (10 s at most) later: sleep meanwhile, keep the watchdog (30 s) fed. */
static uint8_t _wait_cpu2_allows(void)
{
    uint32_t t0 = HAL_GetTick();
    for (;;) {
        __disable_irq();
        if (!LL_HSEM_IsSemaphoreLocked(HSEM, SEM_CPU2_BLOCK) &&
            !(FLASH->SR & FLASH_SR_PESD)) {
            return 1U;        /* returns with IRQs disabled */
        }
        __enable_irq();
        uint32_t el = HAL_GetTick() - t0;
        if (el > 12000U) return 0U;
        if (el >= 5U) {
            WRITE_REG(IWDG->KR, 0x0000AAAAU);
            Power_Nap(5U);
        }
    }
}

/* Flash access while CPU2 may run (AN5289 §4.7). Flash_Begin returns 0 on HSEM timeout. */
static uint8_t s_fl_stack, s_fl_erase;

uint8_t Flash_Begin(void)
{
    __HAL_RCC_HSEM_CLK_ENABLE();
    uint32_t t0 = HAL_GetTick();
    while (LL_HSEM_1StepLock(HSEM, SEM_FLASH)) {
        if ((HAL_GetTick() - t0) > 3000U) return 0U;
    }
    s_fl_stack = BLE_StackRunning();
    s_fl_erase = 0U;
    HAL_FLASH_Unlock();
    __HAL_FLASH_CLEAR_FLAG(FLASH_FLAG_ALL_ERRORS);
    return 1U;
}

void Flash_End(void)
{
    HAL_FLASH_Lock();
    if (s_fl_erase) (void)SHCI_C2_FLASH_EraseActivity(ERASE_ACTIVITY_OFF);
    s_fl_erase = 0U;
    LL_HSEM_ReleaseLock(HSEM, SEM_FLASH, 0U);
}

uint8_t Flash_ErasePage(uint32_t page)
{
    FLASH_EraseInitTypeDef er = {0};
    uint32_t page_err = 0U;
    er.TypeErase = FLASH_TYPEERASE_PAGES;
    er.Page      = page;
    er.NbPages   = 1U;
    /* only an erase (22 ms) needs CPU2's radio timing protection; a double-word write (90 us) does not:
     * announcing erase activity for every log record kept the CPU awake ~0.8 s until the next radio event */
    if (s_fl_stack && !s_fl_erase) { (void)SHCI_C2_FLASH_EraseActivity(ERASE_ACTIVITY_ON); s_fl_erase = 1U; }
    if (!_wait_cpu2_allows()) return 0U;
    HAL_StatusTypeDef st = HAL_FLASHEx_Erase(&er, &page_err);
    __enable_irq();
    return st == HAL_OK;
}

uint8_t Flash_Write(uint32_t addr, const void *data, uint32_t n_dw)
{
    const uint8_t *b = (const uint8_t *)data;
    for (uint32_t i = 0U; i < n_dw; i++) {
        uint64_t dw;
        memcpy(&dw, &b[i * 8U], 8U);
        if (!_wait_cpu2_allows()) return 0U;
        HAL_StatusTypeDef st = HAL_FLASH_Program(FLASH_TYPEPROGRAM_DOUBLEWORD, addr + i * 8U, dw);
        __enable_irq();
        if (st != HAL_OK) return 0U;
    }
    return memcmp((const void *)addr, data, n_dw * 8U) == 0;
}

/* Charge used by the battery (fw 2.2, batt.c): the upper 1 KB of the settings page holds 128 slots
 * {uAh, ~uAh}; the last written one counts. A full area is erased together with the settings. */
#define CHG_ADDR   (CFG_FLASH_ADDR + 0x400UL)
#define CHG_SLOTS  128U
static uint32_t s_chg = 0xFFFFFFFFUL;     /* value in flash, put back after a page erase */

uint8_t Chg_Load(uint32_t *uah)
{
    const uint32_t *w = (const uint32_t *)CHG_ADDR;
    uint8_t found = 0U;
    for (uint32_t i = 0U; i < CHG_SLOTS; i++) {
        if (w[2U * i] == 0xFFFFFFFFUL && w[2U * i + 1U] == 0xFFFFFFFFUL) break;
        if ((w[2U * i] ^ w[2U * i + 1U]) == 0xFFFFFFFFUL) { *uah = w[2U * i]; s_chg = *uah; found = 1U; }   /* raw slot (batt.c) */
    }
    return found;
}

static uint8_t _chg_write(uint32_t slot, uint32_t uah)
{
    uint32_t v[2] = { uah, ~uah };
    return Flash_Write(CHG_ADDR + slot * 8U, v, 1U);
}

static uint8_t _page_write(const CfgRec_t *rec)
{
    if (!Flash_Begin()) return 0U;
    uint8_t ok = 0U;
    for (uint8_t attempt = 0U; attempt < 3U && !ok; attempt++)
        ok = Flash_ErasePage(CFG_FLASH_PAGE) && Flash_Write(CFG_FLASH_ADDR, rec, sizeof(*rec) / 8U) &&
             (s_chg == 0xFFFFFFFFUL || _chg_write(0U, s_chg));
    Flash_End();
    return ok;
}

static void _rec(CfgRec_t *rec)
{
    memset(rec, 0xFF, sizeof(*rec));
    rec->magic = CFG_MAGIC;
    rec->cfg   = g_cfg;
    rec->sum   = _sum(rec);
}

uint8_t Chg_Save(uint32_t uah)
{
    const uint32_t *w = (const uint32_t *)CHG_ADDR;
    uint32_t i = 0U;
    while (i < CHG_SLOTS && !(w[2U * i] == 0xFFFFFFFFUL && w[2U * i + 1U] == 0xFFFFFFFFUL)) i++;
    s_chg = uah;
    if (i == CHG_SLOTS) {                 /* full: erase, settings back, this value in slot 0 */
        CfgRec_t rec;
        _rec(&rec);
        return _page_write(&rec);
    }
    if (!Flash_Begin()) return 0U;
    uint8_t ok = _chg_write(i, uah);
    Flash_End();
    return ok;
}

uint8_t Cfg_Save(void)
{
    CfgRec_t rec;
    _rec(&rec);
    if (memcmp((const void *)CFG_FLASH_ADDR, &rec, sizeof(rec)) == 0) return 1U;
    return _page_write(&rec);
}
