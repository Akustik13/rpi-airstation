#pragma once
#include <stdint.h>

/* Reset causes (log event detail, info JSON "rst") */
enum { RST_POWER = 1, RST_WDG, RST_WWDG, RST_LOWPWR, RST_CMD, RST_FAULT, RST_PIN, RST_BLE, RST_SENSOR, RST_OB, RST_OTA };
/* Supply state with hysteresis */
enum { PWR_OK = 0, PWR_LOW, PWR_CRIT };
/* Log events (LOG_F_EVT records: temp field = code, hum field = detail, press field = extra) */
enum { EV_RESET = 1, EV_PWR_LOW, EV_PWR_CRIT, EV_PWR_OK, EV_SENS_FAIL, EV_SENS_OK };

void        Health_Init(void);              /* after Power_Init: read and clear the reset flags */
void        Health_Reset(uint8_t why);      /* remember why, then NVIC_SystemReset() */
void        Health_FaultPc(uint32_t pc);    /* HardFault / Error_Handler: PC kept for the next boot */
uint8_t     Health_Marked(void);            /* a reset reason is already set */
uint8_t     Health_Cause(void);
uint32_t    Health_CausePc(void);           /* PC of the fault behind RST_FAULT, else 0 */
const char *Health_CauseName(uint8_t c);
uint8_t     Health_Count(uint8_t which);    /* 0 = watchdog, 1 = fault, 2 = brown-out (since power-up) */
uint8_t     Health_BleFails(void);
void        Health_BleOk(void);
uint8_t     Health_Power(uint16_t vdd_mv);  /* new supply state from g_cfg thresholds */
uint8_t     Health_PowerState(void);
const char *Health_PowerName(void);
