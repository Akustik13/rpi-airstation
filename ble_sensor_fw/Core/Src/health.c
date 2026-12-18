/* Health: reset cause (watchdog, fault, brown-out...) and supply voltage state.
 * Counters live in RTC backup registers: they survive any reset and are cleared
 * only by a power loss (marker BKP6 missing). */
#include "health.h"
#include "cfg.h"
#include "main.h"

#define BKP_VALID   0xA15EB0C0UL
#define MARK_MAGIC  0xA15E0000UL       /* BKP3: MARK_MAGIC | reason of a software reset */

static uint8_t  s_cause, s_pwr;
static uint32_t s_pc;

static uint8_t _cnt(uint8_t i) { return (uint8_t)(RTC->BKP4R >> (8U * i)); }
static void _inc(uint8_t i)
{
    uint32_t v = RTC->BKP4R;
    if (((v >> (8U * i)) & 0xFFU) != 0xFFU) RTC->BKP4R = v + (1UL << (8U * i));
}

void Health_Init(void)
{
    uint32_t csr = RCC->CSR;
    HAL_PWR_EnableBkUpAccess();
    uint8_t fresh = RTC->BKP6R != BKP_VALID;
    if (fresh) { RTC->BKP3R = 0U; RTC->BKP4R = 0U; RTC->BKP5R = 0U; RTC->BKP6R = BKP_VALID; }
    uint32_t mark = RTC->BKP3R;
    RTC->BKP3R = 0U;

    if (csr & RCC_CSR_BORRSTF) { s_cause = RST_POWER; if (!fresh) _inc(2); }
    else if (csr & RCC_CSR_IWDGRSTF) { s_cause = RST_WDG; _inc(0); }
    else if (csr & RCC_CSR_WWDGRSTF) { s_cause = RST_WWDG; _inc(0); }
    else if (csr & RCC_CSR_LPWRRSTF) s_cause = RST_LOWPWR;
    else if (csr & RCC_CSR_SFTRSTF) {
        s_cause = (mark & 0xFFFF0000UL) == MARK_MAGIC ? (uint8_t)mark : RST_CMD;
        if (s_cause == RST_FAULT) { s_pc = RTC->BKP5R; _inc(1); }
    }
    else if (csr & RCC_CSR_OBLRSTF) s_cause = RST_OB;
    else s_cause = RST_PIN;
    RCC->CSR |= RCC_CSR_RMVF;
}

void Health_Reset(uint8_t why)
{
    HAL_PWR_EnableBkUpAccess();
    RTC->BKP3R = MARK_MAGIC | why;
    if (why == RST_BLE) _inc(3);
    NVIC_SystemReset();
}

void Health_FaultPc(uint32_t pc) { RTC->BKP5R = pc; RTC->BKP3R = MARK_MAGIC | RST_FAULT; }
uint8_t Health_Marked(void) { return (RTC->BKP3R & 0xFFFF0000UL) == MARK_MAGIC; }

uint8_t  Health_Cause(void)   { return s_cause; }
uint32_t Health_CausePc(void) { return s_cause == RST_FAULT ? s_pc : 0U; }
uint8_t  Health_Count(uint8_t which) { return which < 3U ? _cnt(which) : 0U; }
uint8_t  Health_BleFails(void) { return _cnt(3); }
void     Health_BleOk(void) { RTC->BKP4R &= 0x00FFFFFFUL; }

const char *Health_CauseName(uint8_t c)
{
    static const char *const n[] = { "?", "power", "wdg", "wwdg", "lowpwr", "cmd", "fault", "pin", "ble", "sensor", "ob", "ota" };
    return c < sizeof(n) / sizeof(n[0]) ? n[c] : "?";
}

/* thresholds 0 = off; back up only at threshold + hysteresis */
uint8_t Health_Power(uint16_t mv)
{
    uint16_t h = (uint16_t)(g_cfg.vhyst_10mv * 10U);
    uint8_t st = s_pwr;
    if (mv == 0U) return st;
    if (g_cfg.vcrit_mv && mv < g_cfg.vcrit_mv) st = PWR_CRIT;
    else if (g_cfg.vlow_mv && mv < g_cfg.vlow_mv) st = (st == PWR_CRIT && mv < g_cfg.vcrit_mv + h) ? PWR_CRIT : PWR_LOW;
    else if (st == PWR_CRIT && g_cfg.vcrit_mv && mv < g_cfg.vcrit_mv + h) st = PWR_CRIT;
    else if (st != PWR_OK && g_cfg.vlow_mv && mv < g_cfg.vlow_mv + h) st = PWR_LOW;
    else st = PWR_OK;
    s_pwr = st;
    return st;
}

uint8_t     Health_PowerState(void) { return s_pwr; }
const char *Health_PowerName(void)  { return s_pwr == PWR_CRIT ? "crit" : s_pwr == PWR_LOW ? "low" : "ok"; }
