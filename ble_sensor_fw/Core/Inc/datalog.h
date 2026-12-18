#pragma once
#include <stdint.h>
#include "sensor.h"

/* Data logger: ring of 16-byte records in flash (survives power loss).
 * Region 0x08015000..0x080217FF = 25 pages × 2 KB, 127 records per page (fw ≥ 1.9; 0x08014000, 27 pages before).
 * Page header: magic "ALG1", seq of the first record, ~seq, 0xFFFFFFFF. */
typedef struct __attribute__((packed)) {
    uint32_t t;            /* unix s if LOG_F_UNIX, else seconds since boot */
    int16_t  temp_c100;
    uint16_t hum_c100;
    uint8_t  press_pa[3];  /* u24 little-endian */
    uint8_t  flags;        /* LOG_F_*; 0xFF = record not complete */
    uint16_t gas_100ohm;   /* gas resistance / 100 Ohm */
    uint8_t  batt_pct;
    uint8_t  vdd;          /* (mV - 1500) / 10, 0 = unknown */
} LogRec_t;

_Static_assert(sizeof(LogRec_t) == 16, "LogRec_t must be 16 bytes");

#define LOG_F_UNIX  0x01U
#define LOG_F_TP    0x02U  /* temperature + pressure valid */
#define LOG_F_HUM   0x04U
#define LOG_F_GAS   0x08U
#define LOG_F_EVT   0x40U  /* event (fw 1.5): temp = code, hum = detail, press = extra (health.h EV_*) */
#define LOG_F_BOOT  0x80U  /* first record after power-up / reset */

#define LOG_PAGE_HDR   24U
#define LOG_PAGE_RECS  13U
#define LOG_PAGE_MAX   (LOG_PAGE_HDR + LOG_PAGE_RECS * 16U)   /* 232 B: one GATT value */

void     Log_Init(void);
void     Log_Tick(void);                      /* uptime bookkeeping, every main-loop pass */
uint32_t Log_Uptime(void);                    /* s since boot, no 49-day wrap */
void     Log_SetTime(uint32_t unix_s);
uint32_t Log_Unix(void);                      /* 0 = clock not set since boot */
uint8_t  Log_Append(const SensData_t *d, uint16_t vdd_mv, uint8_t batt_pct);
uint8_t  Log_Event(uint8_t code, uint16_t detail, uint32_t extra, uint16_t vdd_mv, uint8_t batt_pct);
uint8_t  Log_Clear(void);
uint32_t Log_First(void);
uint32_t Log_Next(void);
uint32_t Log_Capacity(void);
uint16_t Log_BuildPage(uint32_t from, uint8_t *out);   /* GATT "log" value, returns length */
