#pragma once
#include <stdint.h>

#define CFG_VERSION  3U
#define CFG_NAME_MAX 11U   /* fits the scan response next to the "AS" descriptor */

/* Persistent settings. Same 40-byte layout is the GATT "config" characteristic
 * (16- and 32-byte writes of the v1 / v2 layouts are still accepted and keep the newer fields). */
typedef struct __attribute__((packed)) {
    uint8_t  version;          /* CFG_VERSION */
    uint8_t  led_mode;         /* led.h LED_MODE_*: 0 off, 1 every measurement, 2 boot only, 3 warnings, 4 heartbeat */
    uint16_t adv_interval_ms;  /* 100..10000 */
    uint16_t meas_period_s;    /* 5..3600 */
    uint8_t  tx_power;         /* aci_hal_set_tx_power_level PA code 0x00..0x1F (0x19 = 0 dBm, 0x1F = +6 dBm) */
    uint8_t  conn_mode;        /* 0 = connectable only in window after boot / reed, 1 = always */
    uint8_t  gas_enable;       /* BME68x/69x heater + gas resistance */
    uint8_t  conn_window_s;    /* 10..255 */
    uint16_t batt_min_mv;      /* 0 % */
    uint16_t batt_max_mv;      /* 100 % */
    uint16_t heater_temp_c;    /* 200..400 */
    /* v2 */
    uint16_t send_mask;        /* CAP_* bits (params.h) of the values to transmit */
    char     name[CFG_NAME_MAX + 1U];   /* advertised name, "" = default */
    uint8_t  batt_low_pct;     /* battery-low flag (BTHome 0x15) at or below this % */
    uint8_t  log_period_min;   /* data logger: record to flash every N min, 0 = off (fw 1.3) */
    /* v3 (fw 1.5): supply voltage control */
    uint16_t vlow_mv;          /* below: economy (low_mode), 0 = off */
    uint16_t vcrit_mv;         /* below: critical - no flash writes, measure every >= 10 min, 0 = off */
    uint8_t  low_mode;         /* LOW_* bits: what economy does */
    uint8_t  vhyst_10mv;       /* back to normal at threshold + this x 10 mV */
    uint8_t  profile;          /* operating mode (fw 1.8): 0 own settings, CFG_PROF_* sets the fields below */
    uint8_t  batt_type;        /* batt.h BATT_* (fw 2.2); a write of 0 keeps it, 0x80 sets 0 "own" */
} AppCfg_t;

/* Operating modes: choosing one sets measurement / advertising period, TX power, LED, gas and
 * log period together (table in cfg.c, docs/PROTOCOL.md §7). Changing any of them by hand -> 0. */
#define CFG_PROF_OWN      0U
#define CFG_PROF_FAST     1U
#define CFG_PROF_NORMAL   2U
#define CFG_PROF_ECO      3U
#define CFG_PROF_MAXLIFE  4U
#define CFG_PROF_MAX      4U

#define LOW_GAS_OFF  0x01U     /* no gas heater */
#define LOW_SLOW     0x02U     /* measure 4x less often */
#define LOW_LED_OFF  0x04U
#define LOW_TX_0DBM  0x08U     /* TX power at most 0 dBm */

_Static_assert(sizeof(AppCfg_t) == 40, "AppCfg_t must be 40 bytes");
#define CFG_V1_SIZE 16U
#define CFG_V2_SIZE 32U

extern AppCfg_t g_cfg;

void    Cfg_Defaults(AppCfg_t *c);
void    Cfg_Clamp(AppCfg_t *c);
void    Cfg_ApplyProfile(AppCfg_t *c);          /* c->profile's values into c */
uint8_t Cfg_ProfileMatches(const AppCfg_t *c);  /* fields still equal c->profile's values */
void    Cfg_Load(void);
uint8_t Cfg_Save(void);   /* main-loop context only (uses SHCI) */

/* flash helpers shared with the data logger (main-loop context only) */
uint8_t Flash_Begin(void);
void    Flash_End(void);
uint8_t Flash_ErasePage(uint32_t page);
uint8_t Flash_Write(uint32_t addr, const void *data, uint32_t n_dw);
