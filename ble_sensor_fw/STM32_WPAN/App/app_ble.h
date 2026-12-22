#pragma once
#include <stdint.h>
#include "sensor.h"
#include "params.h"

void    BLE_SystemPreInit(void);
uint8_t BLE_Init(void);                 /* 1 = stack up and advertising */
void    BLE_Process(void);              /* call from main loop */
void    BLE_SetConnectable(uint8_t on); /* switch ADV_IND / ADV_SCAN_IND */
void    BLE_ApplyRadioCfg(void);        /* re-read tx power / interval from g_cfg */
void    BLE_UpdateData(const MeasList_t *m);      /* adverts (BTHome + descriptor) */
void    BLE_UpdateLive(const SensData_t *d, uint16_t vdd_mv);
void    BLE_UpdateInfo(const MeasList_t *m, uint16_t avail);   /* GATT JSON self-description */
uint8_t BLE_AdvParts(void);
void    BLE_RotateAdv(void);
uint8_t BLE_IsConnected(void);
uint8_t BLE_EventsPending(void);
uint8_t BLE_IsConnectable(void);
void    BLE_Disconnect(void);
const char *BLE_Name(void);
void    BLE_LogRespond(const uint8_t *page, uint16_t len);   /* answer a log-cursor write */

/* set by GATT writes, consumed by main loop */
extern volatile uint8_t g_ble_cfg_written;
extern uint8_t          g_ble_cfg_buf[40];
extern uint8_t          g_tx_cap;          /* TX power ceiling (economy at low supply) */
extern uint8_t          g_ble_cfg_len;
extern volatile uint8_t g_ble_cmd;      /* 0 = none */
extern volatile uint8_t g_ble_log_req;  /* log cursor written, waiting for BLE_LogRespond */
extern uint32_t         g_ble_log_from, g_ble_log_unix;

#define BLE_CMD_MEASURE_NOW   0x01
#define BLE_CMD_REBOOT        0x02
#define BLE_CMD_FACTORY_RESET 0x03
#define BLE_CMD_END_CONFIG    0x04
#define BLE_CMD_LOG_CLEAR     0x05
#define BLE_CMD_TEST_WDG      0x06  /* hang on purpose: the watchdog must reset the tag within 30 s */
#define BLE_CMD_IDENTIFY      0x07  /* "find me": LED flashes for 10 s, whatever led_mode is */
#define BLE_CMD_OTA           0x08  /* reboot into the ST BLE_Ota loader (advertises STM_OTA) to take a new image (fw 1.9) */
#define BLE_CMD_BATT_NEW      0x09  /* new battery: charge used = 0 (fw 2.2) */
#define BLE_CMD_BATT_SAME     0x0A  /* the same battery put back: keep the count, forget the question (fw 2.3) */
#define BLE_CMD_BATT_LEFT0    0x10  /* 0x10..0x1A: a used battery with (cmd - 0x10) x 10 % left (fw 2.3) */
