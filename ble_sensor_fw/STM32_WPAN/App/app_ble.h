#pragma once
#include <stdint.h>
#include "sensor.h"

void    BLE_SystemPreInit(void);
uint8_t BLE_Init(void);                 /* 1 = stack up and advertising */
void    BLE_Process(void);              /* call from main loop */
void    BLE_SetConnectable(uint8_t on); /* switch ADV_IND / ADV_SCAN_IND */
void    BLE_ApplyRadioCfg(void);        /* re-read tx power / interval from g_cfg */
void    BLE_UpdateData(const SensData_t *d, uint16_t vdd_mv, uint8_t batt_pct);
uint8_t BLE_IsConnected(void);
uint8_t BLE_EventsPending(void);
uint8_t BLE_IsConnectable(void);
void    BLE_Disconnect(void);
const char *BLE_Name(void);

/* set by GATT writes, consumed by main loop */
extern volatile uint8_t g_ble_cfg_written;
extern uint8_t          g_ble_cfg_buf[16];
extern volatile uint8_t g_ble_cmd;      /* 0 = none */

#define BLE_CMD_MEASURE_NOW   0x01
#define BLE_CMD_REBOOT        0x02
#define BLE_CMD_FACTORY_RESET 0x03
#define BLE_CMD_END_CONFIG    0x04
