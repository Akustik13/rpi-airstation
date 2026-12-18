#pragma once
#include <stdint.h>

#define CFG_VERSION  1U

/* Persistent settings. Same 16-byte layout is the GATT "config" characteristic. */
typedef struct __attribute__((packed)) {
    uint8_t  version;          /* CFG_VERSION */
    uint8_t  led_mode;         /* 0 = off, 1 = boot + blink on every new packet, 2 = boot only */
    uint16_t adv_interval_ms;  /* 100..10000 */
    uint16_t meas_period_s;    /* 5..3600 */
    uint8_t  tx_power;         /* aci_hal_set_tx_power_level PA code 0x00..0x1F */
    uint8_t  conn_mode;        /* 0 = connectable only in window after boot / reed, 1 = always */
    uint8_t  gas_enable;       /* BME68x/69x heater + gas resistance */
    uint8_t  conn_window_s;    /* 10..255 */
    uint16_t batt_min_mv;      /* 0 % */
    uint16_t batt_max_mv;      /* 100 % */
    uint16_t heater_temp_c;    /* 200..400 */
} AppCfg_t;

_Static_assert(sizeof(AppCfg_t) == 16, "AppCfg_t must be 16 bytes");

extern AppCfg_t g_cfg;

void    Cfg_Defaults(AppCfg_t *c);
void    Cfg_Clamp(AppCfg_t *c);
void    Cfg_Load(void);
uint8_t Cfg_Save(void);   /* main-loop context only (uses SHCI) */
