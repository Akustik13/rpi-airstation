/* Data logger in flash, see datalog.h. Records are numbered by a global sequence
 * number (seq) that only grows, also across "clear", so a reader can fetch only
 * what it has not seen yet. When the newest page is full, the oldest page is erased. */
#include "datalog.h"
#include "cfg.h"
#include "main.h"
#include <string.h>

#define LOG_BASE      0x08015000UL   /* fw 1.9: after the BLE_Ota loader + app (pages 42..66) */
#define LOG_PAGES     25U
#define PAGE_SIZE     2048U
#define RECS_PER_PAGE 127U
#define LOG_MAGIC     0x31474C41UL    /* "ALG1" */

typedef struct { uint32_t magic, seq0, inv, rsv; } PageHdr_t;

static uint8_t  s_have_head, s_head;  /* page index of the newest page */
static uint32_t s_slot;               /* next free slot in the head page */
static uint32_t s_first, s_next;
static uint32_t s_up_s, s_up_ms, s_last_tick;
static uint32_t s_rtc_off;            /* unix - RTC seconds, 0 = clock not set */
#define BKP_MAGIC 0xA15EC10CUL          /* RTC backup registers: DR0 magic, DR1 offset, DR2 ~offset */
static uint8_t  s_boot_pending = 1U;

static inline uint32_t _page_addr(uint32_t p) { return LOG_BASE + p * PAGE_SIZE; }
static inline const PageHdr_t *_hdr(uint32_t p) { return (const PageHdr_t *)_page_addr(p); }
static inline uint8_t _valid(uint32_t p)
{
    const PageHdr_t *h = _hdr(p);
    return h->magic == LOG_MAGIC && (h->seq0 ^ h->inv) == 0xFFFFFFFFUL;
}
static inline const LogRec_t *_rec(uint32_t p, uint32_t slot)
{
    return (const LogRec_t *)(_page_addr(p) + sizeof(PageHdr_t) + slot * sizeof(LogRec_t));
}

static void _scan(void)
{
    s_have_head = 0U;
    uint32_t hi = 0U, lo = 0xFFFFFFFFUL;
    for (uint32_t p = 0U; p < LOG_PAGES; p++) {
        if (!_valid(p)) continue;
        uint32_t s0 = _hdr(p)->seq0;
        if (!s_have_head || s0 >= hi) { hi = s0; s_head = (uint8_t)p; s_have_head = 1U; }
        if (s0 < lo) lo = s0;
    }
    if (!s_have_head) { s_first = s_next; s_slot = RECS_PER_PAGE; return; }
    uint32_t n = 0U;
    while (n < RECS_PER_PAGE && _rec(s_head, n)->t != 0xFFFFFFFFUL) n++;
    s_slot  = n;
    s_next  = hi + n;
    s_first = lo;
}

void Log_Init(void)
{
    s_last_tick = HAL_GetTick();
    if (RTC->BKP0R == BKP_MAGIC && (RTC->BKP1R ^ RTC->BKP2R) == 0xFFFFFFFFUL)
        s_rtc_off = RTC->BKP1R;         /* reset without power loss: clock still valid */
    _scan();
}

void Log_Tick(void)
{
    uint32_t now = HAL_GetTick();
    s_up_ms += now - s_last_tick;
    s_last_tick = now;
    if (s_up_ms >= 1000U) { s_up_s += s_up_ms / 1000U; s_up_ms %= 1000U; }
}

uint32_t Log_Uptime(void) { return s_up_s; }
/* The clock runs on the RTC (LSE crystal), which keeps counting through a reset or reboot.
 * The offset to unix time lives in RTC backup registers: they survive a reset, and are
 * cleared together with the RTC when power is lost — exactly when the clock is unknown. */
static uint32_t _bcd2(uint32_t v) { return (v >> 4) * 10U + (v & 0x0FU); }

static uint32_t _rtc_seconds(void)     /* seconds since the RTC's 2000-01-01 00:00:00 */
{
    uint32_t tr, dr, tr2;
    do { tr = RTC->TR; dr = RTC->DR; tr2 = RTC->TR; } while (tr != tr2);
    int32_t y = 2000 + (int32_t)_bcd2((dr >> 16) & 0xFFU);
    uint32_t m = _bcd2((dr >> 8) & 0x1FU), d = _bcd2(dr & 0x3FU);
    /* days from civil (H. Hinnant), relative to 2000-01-01 */
    y -= m <= 2U;
    int32_t era = y / 400, yoe = y - era * 400;
    int32_t doy = (int32_t)((153U * (m > 2U ? m - 3U : m + 9U) + 2U) / 5U + d - 1U);
    int32_t doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    int32_t days = era * 146097 + doe - 730425;          /* 730425 = days(2000-01-01) */
    return (uint32_t)days * 86400UL + _bcd2((tr >> 16) & 0x3FU) * 3600UL +
           _bcd2((tr >> 8) & 0x7FU) * 60UL + _bcd2(tr & 0x7FU);
}

void Log_SetTime(uint32_t unix_s)
{
    if (unix_s <= 1600000000UL) return;
    s_rtc_off = unix_s - _rtc_seconds();
    HAL_PWR_EnableBkUpAccess();
    RTC->BKP1R = s_rtc_off;
    RTC->BKP2R = ~s_rtc_off;
    RTC->BKP0R = BKP_MAGIC;
}

uint32_t Log_Unix(void) { return s_rtc_off ? s_rtc_off + _rtc_seconds() : 0U; }
uint32_t Log_First(void)  { return s_first; }
uint32_t Log_Next(void)   { return s_next; }
uint32_t Log_Capacity(void) { return (LOG_PAGES - 1U) * RECS_PER_PAGE; }

/* start a new head page (erasing the oldest one when the ring is full) */
static uint8_t _new_page(void)
{
    uint32_t p = s_have_head ? (s_head + 1U) % LOG_PAGES : 0U;
    PageHdr_t h = { LOG_MAGIC, s_next, ~s_next, 0xFFFFFFFFUL };
    uint8_t ok = 0U;
    for (uint8_t a = 0U; a < 2U && !ok; a++)
        ok = Flash_ErasePage((_page_addr(p) - FLASH_BASE) / PAGE_SIZE) &&
             Flash_Write(_page_addr(p), &h, sizeof(h) / 8U);
    if (!ok) return 0U;
    s_head = (uint8_t)p; s_have_head = 1U; s_slot = 0U;
    uint32_t lo = s_next;                          /* oldest page may just have gone */
    for (uint32_t q = 0U; q < LOG_PAGES; q++)
        if (_valid(q) && _hdr(q)->seq0 < lo) lo = _hdr(q)->seq0;
    s_first = lo;
    return 1U;
}

static uint8_t _put(LogRec_t *rp, uint16_t vdd_mv, uint8_t batt_pct);

uint8_t Log_Append(const SensData_t *d, uint16_t vdd_mv, uint8_t batt_pct)
{
    LogRec_t r;
    memset(&r, 0, sizeof(r));
    uint32_t unix = Log_Unix();
    r.t = unix ? unix : s_up_s;
    r.flags = unix ? LOG_F_UNIX : 0U;
    if (s_boot_pending) r.flags |= LOG_F_BOOT;
    if (d->valid) {
        r.temp_c100 = d->temp_c100;
        uint32_t pa = d->press_pa > 0xFFFFFFUL ? 0xFFFFFFUL : d->press_pa;
        r.press_pa[0] = (uint8_t)pa; r.press_pa[1] = (uint8_t)(pa >> 8); r.press_pa[2] = (uint8_t)(pa >> 16);
        r.flags |= LOG_F_TP;
        if (d->has_hum) { r.hum_c100 = d->hum_c100; r.flags |= LOG_F_HUM; }
        if (d->gas_valid) {
            uint32_t g = d->gas_ohm / 100U;
            r.gas_100ohm = (uint16_t)(g > 0xFFFFU ? 0xFFFFU : g);
            r.flags |= LOG_F_GAS;
        }
    }
    return _put(&r, vdd_mv, batt_pct);
}

uint8_t Log_Event(uint8_t code, uint16_t detail, uint32_t extra, uint16_t vdd_mv, uint8_t batt_pct)
{
    LogRec_t r;
    memset(&r, 0, sizeof(r));
    uint32_t unix = Log_Unix();
    r.t = unix ? unix : s_up_s;
    r.flags = (uint8_t)(LOG_F_EVT | (unix ? LOG_F_UNIX : 0U) | (s_boot_pending ? LOG_F_BOOT : 0U));
    r.temp_c100 = (int16_t)code;
    r.hum_c100 = detail;
    r.press_pa[0] = (uint8_t)extra; r.press_pa[1] = (uint8_t)(extra >> 8); r.press_pa[2] = (uint8_t)(extra >> 16);
    return _put(&r, vdd_mv, batt_pct);
}

static uint8_t _put(LogRec_t *rp, uint16_t vdd_mv, uint8_t batt_pct)
{
    LogRec_t r = *rp;
    r.batt_pct = batt_pct;
    r.vdd = vdd_mv > 1500U ? (uint8_t)(((vdd_mv - 1500U) / 10U) > 255U ? 255U : (vdd_mv - 1500U) / 10U) : 0U;

    if (!Flash_Begin()) return 0U;
    uint8_t ok = 1U;
    if (!s_have_head || s_slot >= RECS_PER_PAGE) ok = _new_page();
    if (ok) {
        uint32_t addr = (uint32_t)_rec(s_head, s_slot);
        ok = Flash_Write(addr, &r, sizeof(r) / 8U);
        s_slot++;                                   /* a failed slot is skipped, never rewritten */
        s_next++;
    }
    Flash_End();
    if (ok) s_boot_pending = 0U;
    return ok;
}

uint8_t Log_Clear(void)
{
    if (!Flash_Begin()) return 0U;
    uint8_t ok = 1U;
    for (uint32_t p = 0U; p < LOG_PAGES; p++) {
        if (*(const uint32_t *)_page_addr(p) == 0xFFFFFFFFUL && _rec(p, 0)->t == 0xFFFFFFFFUL) continue;
        if (!Flash_ErasePage((_page_addr(p) - FLASH_BASE) / PAGE_SIZE)) ok = 0U;
    }
    s_have_head = 0U; s_slot = RECS_PER_PAGE; s_first = s_next;
    if (ok) ok = _new_page();       /* empty page 0 keeps the numbering across a reboot */
    Flash_End();
    return ok;
}

/* GATT "log" value: header + up to LOG_PAGE_RECS consecutive records from `from`.
 * Header (24 B): first u32, next u32, start u32, n u8, rec_size u8, period_min u8,
 * flags u8 (bit0 clock set), uptime_s u32, unix_now u32 (0 = clock not set). */
uint16_t Log_BuildPage(uint32_t from, uint8_t *out)
{
    if (from < s_first) from = s_first;
    if (from > s_next) from = s_next;
    uint32_t n = s_next - from;
    if (n > LOG_PAGE_RECS) n = LOG_PAGE_RECS;
    uint32_t unix = Log_Unix();
    memcpy(&out[0], &s_first, 4);
    memcpy(&out[4], &s_next, 4);
    memcpy(&out[8], &from, 4);
    out[12] = (uint8_t)n;
    out[13] = (uint8_t)sizeof(LogRec_t);
    out[14] = g_cfg.log_period_min;
    out[15] = unix ? 1U : 0U;
    memcpy(&out[16], &s_up_s, 4);
    memcpy(&out[20], &unix, 4);
    uint8_t *o = &out[LOG_PAGE_HDR];
    for (uint32_t i = 0U; i < n; i++, o += sizeof(LogRec_t)) {
        uint32_t seq = from + i;
        const LogRec_t *r = NULL;
        for (uint32_t p = 0U; p < LOG_PAGES && !r; p++) {
            if (!_valid(p)) continue;
            uint32_t s0 = _hdr(p)->seq0;
            if (seq >= s0 && seq < s0 + RECS_PER_PAGE) r = _rec(p, seq - s0);
        }
        if (r) memcpy(o, r, sizeof(LogRec_t));
        else   memset(o, 0xFF, sizeof(LogRec_t));     /* gap: reader skips flags == 0xFF */
    }
    return (uint16_t)(LOG_PAGE_HDR + n * sizeof(LogRec_t));
}
