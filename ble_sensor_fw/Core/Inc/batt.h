#pragma once
#include <stdint.h>
#include "cfg.h"

/* Battery type (config byte 39, fw 2.2). A write of 0 keeps the current type (older station / app
 * versions send 0 there), BATT_SET_OWN selects 0 "own": percent linear between batt_min_mv and batt_max_mv. */
#define BATT_OWN       0U
#define BATT_CR2032    1U   /* Li-MnO2 coin, 220 mAh: percent from the voltage curve */
#define BATT_AAA_ALK   2U   /* 2 x AAA alkaline, 1000 mAh: voltage curve */
#define BATT_AA_ALK    3U   /* 2 x AA alkaline, 2500 mAh: voltage curve */
#define BATT_ER14250   4U   /* 1/2 AA Li-SOCl2 3.6 V, 1200 mAh: flat voltage, percent from charge used */
#define BATT_ER14505   5U   /* AA Li-SOCl2 3.6 V, 2400 mAh: charge used */
#define BATT_TYPE_MAX  5U
#define BATT_SET_OWN   0x80U

void     Batt_Init(void);                       /* after Cfg_Load: charge used from RTC backup or flash */
void     Batt_ApplyType(AppCfg_t *c);           /* type chosen: voltage range and supply thresholds */
uint8_t  Batt_Pct(uint16_t mv);
void     Batt_Tick(uint32_t now_ms, uint8_t connected);   /* every main-loop pass */
void     Batt_Heater(uint16_t ms);              /* gas heater ran this long */
void     Batt_New(void);                        /* fresh battery: charge used = 0 */
void     Batt_SetLeft(uint8_t pct);             /* a used battery put in: about pct % left (fw 2.3) */
void     Batt_Ack(void);                        /* "the same battery": forget the power-up question */
uint16_t Batt_PowerUpV0(void);                  /* power-up not answered yet: supply mV before (1 = unknown), 0 = none */
uint16_t Batt_PowerUpV1(void);                  /* ... and after, mV */
uint8_t  Batt_Save(uint8_t force);              /* charge used to flash when it moved enough (main loop) */
uint32_t Batt_UsedUah(void);
uint16_t Batt_CapMah(void);                     /* 0 = unknown (own) */
uint16_t Batt_AvgUa10(void);                    /* average current, 0.1 uA */
int32_t  Batt_DaysLeft(void);                   /* at the last voltage seen; -1 = unknown */
uint8_t  Batt_HourTick(void);                   /* 1 once an hour: the average was updated */
