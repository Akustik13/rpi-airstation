#pragma once
#include <stdint.h>

#define CFG_VERSION  2U
#define CFG_NAME_MAX 11U   /* fits the scan response next to the "AS" descriptor */

/* Persistent settings. Same 32-byte layout is the GATT "config" characteristic
 * (a 16-byte write of the v1 layout is still accepted and keeps the new fields). */
typedef struct __attribute__((packed)) {
    uint8_t  version;          /* CFG_VERSION */
    uint8_t  led_mode;         /* 0 = off, 1 = boot + blink on every new packet, 2 = boot only */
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
} AppCfg_t;

_Static_assert(sizeof(AppCfg_t) == 32, "AppCfg_t must be 32 bytes");
#define CFG_V1_SIZE 16U

extern AppCfg_t g_cfg;

void    Cfg_Defaults(AppCfg_t *c);
void    Cfg_Clamp(AppCfg_t *c);
void    Cfg_Load(void);
uint8_t Cfg_Save(void);   /* main-loop context only (uses SHCI) */

/* flash helpers shared with the data logger (main-loop context only) */
uint8_t Flash_Begin(void);
void    Flash_End(void);
uint8_t Flash_ErasePage(uint32_t page);
uint8_t Flash_Write(uint32_t addr, const void *data, uint32_t n_dw);
