/* BLE layer: CPU2 bring-up, BTHome v2 advertising, GATT config service.
 *
 * Advertising (legacy, 31 B):
 *   ADV  : Flags + Service Data 0xFCD2 (BTHome v2: packet id, battery %, temperature,
 *          humidity, pressure, voltage)
 *   SCAN : Complete Local Name "AirSens-XXXX" + Manufacturer data 0xFFFF
 *          ("AS", sensor type, flags, gas resistance Ohm u32 LE)
 *   Type : ADV_IND (connectable) during the config window, ADV_SCAN_IND otherwise.
 *
 * GATT service 6e5a0000-7b1c-4f3a-9a52-415253454e53:
 *   ...0001 config  R/W  16 B  (AppCfg_t, see cfg.h) — written value is saved to flash
 *   ...0002 live    R/N  16 B  type, flags, T×100, RH×100, P Pa, gas Ohm, VDD mV
 *   ...0003 command W    1 B   1 measure now, 2 reboot, 3 factory defaults, 4 end config
 */
#include "app_ble.h"
#include "app_common.h"
#include "ble_common.h"
#include "ble_hal_aci.h"
#include "ble_gap_aci.h"
#include "ble_gatt_aci.h"
#include "ble_hci_le.h"
#include "ble_legacy.h"
#include "ble_vs_codes.h"
#include "hci_tl.h"
#include "shci_tl.h"
#include "shci.h"
#include "tl.h"
#include "stm32_seq.h"
#include "hw.h"
#include "cfg.h"
#include "main.h"
#include "stm32wbxx_ll_ipcc.h"
#include "stm32wbxx_ll_exti.h"
#include <string.h>
#include <stdio.h>

/* ── debug counters (read over SWD) ─────────────────────────────────────── */
volatile uint32_t g_ble_init_stage;     /* last reached step of BLE_Init */
volatile uint32_t g_ble_last_err;       /* last non-zero tBleStatus | (step << 8) */
volatile uint32_t g_ble_adv_updates;
volatile uint32_t g_ble_cpu2_ready_kind = 0xFFU;

volatile uint8_t  g_ble_cfg_written;
uint8_t           g_ble_cfg_buf[16];
volatile uint8_t  g_ble_cmd;

/* ── state ───────────────────────────────────────────────────────────────── */
static volatile uint8_t s_cpu2_ready;
static volatile uint8_t s_shci_evt_pending;
static volatile uint8_t s_hci_evt_pending;
static uint8_t  s_stack_up;
static volatile uint8_t s_connected;
static volatile uint8_t s_restart_adv;
static uint8_t  s_adv_on;
static uint8_t  s_connectable;
static uint16_t s_conn_handle = 0xFFFFU;
static uint16_t s_svc, s_ch_cfg, s_ch_live, s_ch_cmd;
static uint8_t  s_adv[31], s_adv_len;
static uint8_t  s_srsp[31], s_srsp_len;
static uint8_t  s_packet_id;
static char     s_name[CFG_GAP_DEVICE_NAME_LENGTH + 1];

/* 6e5a000X-7b1c-4f3a-9a52-415253454e53, little-endian */
#define UUID128(x) { 0x53,0x4e,0x45,0x53,0x52,0x41,0x52,0x9a,0x3a,0x4f,0x1c,0x7b,(x),0x00,0x5a,0x6e }
static const uint8_t k_uuid_svc[16]  = UUID128(0x00);
static const uint8_t k_uuid_cfg[16]  = UUID128(0x01);
static const uint8_t k_uuid_live[16] = UUID128(0x02);
static const uint8_t k_uuid_cmd[16]  = UUID128(0x03);

/* ── shared memory (RAM_SHARED) ─────────────────────────────────────────── */
#define POOL_SIZE  (CFG_TLBLE_EVT_QUEUE_LENGTH * 4U * \
                    DIVC((sizeof(TL_PacketHeader_t) + TL_BLE_EVENT_FRAME_SIZE), 4U))
PLACE_IN_SECTION("MB_MEM1") ALIGN(4) static TL_CmdPacket_t s_BleCmdBuffer;
PLACE_IN_SECTION("MB_MEM2") ALIGN(4) static uint8_t s_SysSpareEvtBuf[sizeof(TL_PacketHeader_t) + TL_EVT_HDR_SIZE + 255U];
PLACE_IN_SECTION("MB_MEM2") ALIGN(4) static TL_CmdPacket_t s_ShciCmdBuffer;
PLACE_IN_SECTION("MB_MEM2") ALIGN(4) static uint8_t s_BleSpareEvtBuf[sizeof(TL_PacketHeader_t) + TL_EVT_HDR_SIZE + 255U];
PLACE_IN_SECTION("MB_MEM2") ALIGN(4) static uint8_t s_EvtPool[POOL_SIZE];

static void _SysEvtHandler(void *p);
static void _SysStatusNot(SHCI_TL_CmdStatus_t s) { (void)s; }
static void _BleUserEvtRx(void *p);
static void _BleStatusNot(HCI_TL_CmdStatus_t s) { (void)s; }

static void _err(uint8_t step, tBleStatus st)
{
    if (st != BLE_STATUS_SUCCESS) g_ble_last_err = ((uint32_t)step << 8) | st;
}

uint8_t BLE_StackRunning(void) { return s_stack_up; }
uint8_t BLE_IsConnected(void)  { return s_connected; }
uint8_t BLE_EventsPending(void)
{
    return (s_hci_evt_pending || s_shci_evt_pending || s_restart_adv ||
            (IPCC->C2TOC1SR & ~IPCC->C1MR & 0x3FU)) ? 1U : 0U;
}
uint8_t BLE_IsConnectable(void){ return s_connectable; }
const char *BLE_Name(void)     { return s_name; }

/* Clear IPCC flags that survive NRST (stale C1->C2 command hangs CPU2 before READY). */
void BLE_SystemPreInit(void)
{
    const uint32_t all = LL_IPCC_CHANNEL_1 | LL_IPCC_CHANNEL_2 | LL_IPCC_CHANNEL_3 |
                         LL_IPCC_CHANNEL_4 | LL_IPCC_CHANNEL_5 | LL_IPCC_CHANNEL_6;
    LL_AHB3_GRP1_EnableClock(LL_AHB3_GRP1_PERIPH_IPCC);
    LL_C1_IPCC_ClearFlag_CHx(IPCC, all);
    LL_C2_IPCC_ClearFlag_CHx(IPCC, all);
    LL_C1_IPCC_DisableTransmitChannel(IPCC, all);
    LL_C2_IPCC_DisableTransmitChannel(IPCC, all);
    LL_C1_IPCC_DisableReceiveChannel(IPCC, all);
    LL_C2_IPCC_DisableReceiveChannel(IPCC, all);
}

static void _bd_addr(uint8_t *a)
{
    const uint32_t udn = LL_FLASH_GetUDN();
    if (udn != 0xFFFFFFFFUL) {
        const uint32_t company = LL_FLASH_GetSTCompanyID();
        const uint32_t devid   = LL_FLASH_GetDeviceID();
        a[0] = (uint8_t)udn; a[1] = (uint8_t)(udn >> 8); a[2] = (uint8_t)(udn >> 16);
        a[3] = (uint8_t)company; a[4] = (uint8_t)(devid >> 8); a[5] = (uint8_t)(devid | 0xC0U);
    } else {
        a[0] = 0x01; a[1] = 0x00; a[2] = 0x00; a[3] = 0xAA; a[4] = 0xBB; a[5] = 0xCC;
    }
}

static uint8_t _wait_ready(uint32_t timeout_ms)
{
    uint32_t t0 = HAL_GetTick();
    while (!s_cpu2_ready) {
        if (s_shci_evt_pending) { s_shci_evt_pending = 0U; shci_user_evt_proc(); }
        if ((HAL_GetTick() - t0) > timeout_ms) return 0U;
    }
    return 1U;
}

static void _gatt_service_init(void)
{
    Service_UUID_t su; Char_UUID_t cu;
    memcpy(su.Service_UUID_128, k_uuid_svc, 16);
    _err(20, aci_gatt_add_service(UUID_TYPE_128, &su, PRIMARY_SERVICE, 9U, &s_svc));

    memcpy(cu.Char_UUID_128, k_uuid_cfg, 16);
    _err(21, aci_gatt_add_char(s_svc, UUID_TYPE_128, &cu, sizeof(AppCfg_t),
                               CHAR_PROP_READ | CHAR_PROP_WRITE, ATTR_PERMISSION_NONE,
                               GATT_NOTIFY_ATTRIBUTE_WRITE, 16U, CHAR_VALUE_LEN_CONSTANT, &s_ch_cfg));
    memcpy(cu.Char_UUID_128, k_uuid_live, 16);
    _err(22, aci_gatt_add_char(s_svc, UUID_TYPE_128, &cu, 16U,
                               CHAR_PROP_READ | CHAR_PROP_NOTIFY, ATTR_PERMISSION_NONE,
                               GATT_DONT_NOTIFY_EVENTS, 16U, CHAR_VALUE_LEN_CONSTANT, &s_ch_live));
    memcpy(cu.Char_UUID_128, k_uuid_cmd, 16);
    _err(23, aci_gatt_add_char(s_svc, UUID_TYPE_128, &cu, 1U,
                               CHAR_PROP_WRITE | CHAR_PROP_WRITE_WITHOUT_RESP, ATTR_PERMISSION_NONE,
                               GATT_NOTIFY_ATTRIBUTE_WRITE, 16U, CHAR_VALUE_LEN_CONSTANT, &s_ch_cmd));

    _err(24, aci_gatt_update_char_value(s_svc, s_ch_cfg, 0U, sizeof(AppCfg_t), (const uint8_t *)&g_cfg));
}

static void _gap_init(void)
{
    uint8_t bd[6];
    uint16_t gap_svc, gap_name, gap_app;
    const uint8_t ir[16] = CFG_BLE_IR;
    const uint8_t er[16] = CFG_BLE_ER;

    hci_reset();
    _bd_addr(bd);
    aci_hal_write_config_data(CONFIG_DATA_PUBADDR_OFFSET, CONFIG_DATA_PUBADDR_LEN, bd);
    aci_hal_write_config_data(CONFIG_DATA_IR_OFFSET, CONFIG_DATA_IR_LEN, ir);
    aci_hal_write_config_data(CONFIG_DATA_ER_OFFSET, CONFIG_DATA_ER_LEN, er);
    aci_hal_set_tx_power_level(1U, g_cfg.tx_power);
    aci_gatt_init();

    (void)snprintf(s_name, sizeof(s_name), "AirSens-%02X%02X", bd[1], bd[0]);
    _err(10, aci_gap_init(GAP_PERIPHERAL_ROLE, PRIVACY_DISABLED, (uint8_t)strlen(s_name),
                          &gap_svc, &gap_name, &gap_app));
    aci_gatt_update_char_value(gap_svc, gap_name, 0U, (uint8_t)strlen(s_name), (const uint8_t *)s_name);
    aci_gap_set_io_capability(CFG_IO_CAPABILITY);
    aci_gap_set_authentication_requirement(CFG_BONDING_MODE, CFG_MITM_PROTECTION, CFG_SC_SUPPORT,
                                           CFG_KEYPRESS_NOTIFICATION_SUPPORT, CFG_ENCRYPTION_KEY_SIZE_MIN,
                                           CFG_ENCRYPTION_KEY_SIZE_MAX, CFG_USED_FIXED_PIN, CFG_FIXED_PIN,
                                           GAP_PUBLIC_ADDR);
}

uint8_t BLE_Init(void)
{
    LL_EXTI_EnableIT_32_63(LL_EXTI_LINE_36 | LL_EXTI_LINE_38);   /* IPCC, HSEM wake-up */
    UTIL_SEQ_RegTask(1U << CFG_TASK_HCI_ASYNCH_EVT_ID, UTIL_SEQ_RFU, hci_user_evt_proc);
    UTIL_SEQ_RegTask(1U << CFG_TASK_SYSTEM_HCI_ASYNCH_EVT_ID, UTIL_SEQ_RFU, shci_user_evt_proc);

    g_ble_init_stage = 1U;
    HW_IPCC_Init();
    TL_Init();
    SHCI_TL_HciInitConf_t shci_cfg = { (uint8_t *)&s_ShciCmdBuffer, _SysStatusNot };
    shci_init(_SysEvtHandler, (void *)&shci_cfg);
    TL_MM_Config_t mm = {0};
    mm.p_BleSpareEvtBuffer    = s_BleSpareEvtBuf;
    mm.p_SystemSpareEvtBuffer = s_SysSpareEvtBuf;
    mm.p_AsynchEvtPool        = s_EvtPool;
    mm.AsynchEvtPoolSize      = sizeof(s_EvtPool);
    TL_MM_Init(&mm);

    g_ble_init_stage = 2U;
    s_cpu2_ready = 0U;
    TL_Enable();
    if (!_wait_ready(10000U)) { g_ble_init_stage = 0xE2U; return 0U; }

    if (g_ble_cpu2_ready_kind == FUS_FW_RUNNING) {
        /* CPU2 is in FUS (e.g. after a CubeProgrammer FUS command) — start the BLE stack.
         * CPU2 reboots and sends a second READY. */
        g_ble_init_stage = 3U;
        s_cpu2_ready = 0U;
        (void)SHCI_C2_FUS_StartWs();
        if (!_wait_ready(10000U) || g_ble_cpu2_ready_kind != WIRELESS_FW_RUNNING) {
            g_ble_init_stage = 0xE3U; return 0U;
        }
    }

    g_ble_init_stage = 4U;
    HCI_TL_HciInitConf_t hci_cfg = { (uint8_t *)&s_BleCmdBuffer, _BleStatusNot };
    hci_init(_BleUserEvtRx, (void *)&hci_cfg);

    SHCI_C2_Ble_Init_Cmd_Packet_t ble_init = {
        {{0, 0, 0}},
        {
            0U, 0U,
            CFG_BLE_NUM_GATT_ATTRIBUTES, CFG_BLE_NUM_GATT_SERVICES, CFG_BLE_ATT_VALUE_ARRAY_SIZE,
            CFG_BLE_NUM_LINK, CFG_BLE_DATA_LENGTH_EXTENSION, CFG_BLE_PREPARE_WRITE_LIST_SIZE,
            CFG_BLE_MBLOCK_COUNT, CFG_BLE_MAX_ATT_MTU, CFG_BLE_PERIPHERAL_SCA, CFG_BLE_CENTRAL_SCA,
            CFG_BLE_LS_SOURCE, CFG_BLE_MAX_CONN_EVENT_LENGTH, CFG_BLE_HSE_STARTUP_TIME,
            CFG_BLE_VITERBI_MODE, CFG_BLE_OPTIONS, 0U, CFG_BLE_MAX_COC_INITIATOR_NBR,
            CFG_BLE_MIN_TX_POWER, CFG_BLE_MAX_TX_POWER, CFG_BLE_RX_MODEL_CONFIG,
            CFG_BLE_MAX_ADV_SET_NBR, CFG_BLE_MAX_ADV_DATA_LEN, CFG_BLE_TX_PATH_COMPENS,
            CFG_BLE_RX_PATH_COMPENS, CFG_BLE_CORE_VERSION, CFG_BLE_OPTIONS_EXT,
            CFG_BLE_MAX_ADD_EATT_BEARERS,
        }
    };
    if (SHCI_C2_BLE_Init(&ble_init) != SHCI_Success) { g_ble_init_stage = 0xE4U; return 0U; }

    g_ble_init_stage = 5U;
    _gap_init();
    _gatt_service_init();
    s_stack_up = 1U;
    g_ble_init_stage = 6U;
    return 1U;
}

/* ── advertising ─────────────────────────────────────────────────────────── */
static void _push_adv_data(void)
{
    uint8_t buf[31];
    memset(buf, 0, sizeof(buf)); memcpy(buf, s_adv, s_adv_len);
    _err(40, hci_le_set_advertising_data(s_adv_len, buf));
    memset(buf, 0, sizeof(buf)); memcpy(buf, s_srsp, s_srsp_len);
    _err(41, hci_le_set_scan_response_data(s_srsp_len, buf));
}

static void _adv_start(void)
{
    if (!s_stack_up || s_connected) return;
    if (s_adv_on) { aci_gap_set_non_discoverable(); s_adv_on = 0U; }

    uint16_t units = (uint16_t)((uint32_t)g_cfg.adv_interval_ms * 8U / 5U);
    tBleStatus st = aci_gap_set_discoverable(s_connectable ? ADV_IND : ADV_SCAN_IND,
                                             units, units, GAP_PUBLIC_ADDR, NO_WHITE_LIST_USE,
                                             0U, NULL, 0U, NULL, 0U, 0U);
    _err(30, st);
    if (st != BLE_STATUS_SUCCESS) return;
    s_adv_on = 1U;
    if (s_adv_len) _push_adv_data();
}

void BLE_SetConnectable(uint8_t on)
{
    on = on ? 1U : 0U;
    if (on == s_connectable && s_adv_on) return;
    s_connectable = on;
    _adv_start();
}

void BLE_ApplyRadioCfg(void)
{
    if (!s_stack_up) return;
    aci_hal_set_tx_power_level(1U, g_cfg.tx_power);
    aci_gatt_update_char_value(s_svc, s_ch_cfg, 0U, sizeof(AppCfg_t), (const uint8_t *)&g_cfg);
    _adv_start();
}

static inline void _put16(uint8_t *p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }

void BLE_UpdateData(const SensData_t *d, uint16_t vdd_mv, uint8_t batt_pct)
{
    /* ADV: Flags + BTHome v2 service data (object ids in ascending order) */
    uint8_t *a = s_adv, n = 0U;
    a[n++] = 2U; a[n++] = AD_TYPE_FLAGS;
    a[n++] = FLAG_BIT_LE_GENERAL_DISCOVERABLE_MODE | FLAG_BIT_BR_EDR_NOT_SUPPORTED;
    uint8_t len_at = n++;
    a[n++] = AD_TYPE_SERVICE_DATA;
    a[n++] = 0xD2U; a[n++] = 0xFCU;          /* UUID 0xFCD2 */
    a[n++] = 0x40U;                          /* BTHome v2, unencrypted, regular interval */
    a[n++] = 0x00U; a[n++] = ++s_packet_id;  /* packet id */
    a[n++] = 0x01U; a[n++] = batt_pct;       /* battery % */
    if (d->valid) {
        a[n++] = 0x02U; _put16(&a[n], (uint16_t)d->temp_c100); n += 2U;          /* °C ×0.01 */
        if (d->has_hum) { a[n++] = 0x03U; _put16(&a[n], d->hum_c100); n += 2U; }  /* % ×0.01 */
        uint32_t p = d->press_pa;                                                 /* hPa ×0.01 = Pa */
        a[n++] = 0x04U; a[n++] = (uint8_t)p; a[n++] = (uint8_t)(p >> 8); a[n++] = (uint8_t)(p >> 16);
    }
    a[n++] = 0x0CU; _put16(&a[n], vdd_mv); n += 2U;                               /* V ×0.001 */
    a[len_at] = (uint8_t)(n - len_at - 1U);
    s_adv_len = n;

    /* SCAN_RSP: name + manufacturer data with gas resistance */
    uint8_t *s = s_srsp, m = 0U;
    uint8_t nl = (uint8_t)strlen(s_name);
    s[m++] = (uint8_t)(nl + 1U); s[m++] = AD_TYPE_COMPLETE_LOCAL_NAME;
    memcpy(&s[m], s_name, nl); m += nl;
    s[m++] = 11U; s[m++] = AD_TYPE_MANUFACTURER_SPECIFIC_DATA;
    s[m++] = 0xFFU; s[m++] = 0xFFU; s[m++] = 'A'; s[m++] = 'S';
    s[m++] = g_sens_type;
    s[m++] = (uint8_t)((d->valid ? 1U : 0U) | (d->gas_valid ? 2U : 0U));
    uint32_t g = d->gas_ohm;
    s[m++] = (uint8_t)g; s[m++] = (uint8_t)(g >> 8); s[m++] = (uint8_t)(g >> 16); s[m++] = (uint8_t)(g >> 24);
    s_srsp_len = m;

    if (s_adv_on) _push_adv_data();
    g_ble_adv_updates++;

    /* live characteristic */
    if (s_stack_up) {
        uint8_t live[16]; uint8_t k = 0U;
        live[k++] = g_sens_type;
        live[k++] = (uint8_t)((d->valid ? 1U : 0U) | (d->has_hum ? 2U : 0U) | (d->gas_valid ? 4U : 0U));
        _put16(&live[k], (uint16_t)d->temp_c100); k += 2U;
        _put16(&live[k], d->hum_c100); k += 2U;
        memcpy(&live[k], &d->press_pa, 4); k += 4U;
        memcpy(&live[k], &d->gas_ohm, 4); k += 4U;
        _put16(&live[k], vdd_mv);
        aci_gatt_update_char_value(s_svc, s_ch_live, 0U, 16U, live);
    }
}

void BLE_Disconnect(void)
{
    if (s_connected) aci_gap_terminate(s_conn_handle, 0x13U);
}

/* ── event processing (main loop) ───────────────────────────────────────── */
void BLE_Process(void)
{
    if (!s_stack_up) return;
    uint32_t rx_pending = IPCC->C2TOC1SR & ~IPCC->C1MR & 0x3FU;
    if (rx_pending) HW_IPCC_Rx_Handler();
    while (s_shci_evt_pending) { s_shci_evt_pending = 0U; shci_user_evt_proc(); }
    while (s_hci_evt_pending)  { s_hci_evt_pending  = 0U; hci_user_evt_proc(); }

    /* ACI calls are not allowed inside hci_user_evt_proc() — deferred here */
    if (s_restart_adv && !s_connected) {
        s_restart_adv = 0U;
        s_adv_on = 0U;
        _adv_start();
    }
}

static void _BleUserEvtRx(void *pPayload)
{
    tHCI_UserEvtRxParam *param = (tHCI_UserEvtRxParam *)pPayload;
    hci_event_pckt *ev = (hci_event_pckt *)((hci_uart_pckt *)&param->pckt->evtserial)->data;

    switch (ev->evt) {
    case HCI_DISCONNECTION_COMPLETE_EVT_CODE:
        s_connected   = 0U;
        s_conn_handle = 0xFFFFU;
        s_restart_adv = 1U;
        break;

    case HCI_LE_META_EVT_CODE: {
        evt_le_meta_event *meta = (evt_le_meta_event *)ev->data;
        if (meta->subevent == HCI_LE_CONNECTION_COMPLETE_SUBEVT_CODE) {
            s_conn_handle = ((hci_le_connection_complete_event_rp0 *)meta->data)->Connection_Handle;
            s_connected = 1U; s_adv_on = 0U;
        } else if (meta->subevent == HCI_LE_ENHANCED_CONNECTION_COMPLETE_SUBEVT_CODE) {
            s_conn_handle = ((hci_le_enhanced_connection_complete_event_rp0 *)meta->data)->Connection_Handle;
            s_connected = 1U; s_adv_on = 0U;
        }
        break;
    }

    case HCI_VENDOR_SPECIFIC_DEBUG_EVT_CODE: {
        evt_blecore_aci *bc = (evt_blecore_aci *)ev->data;
        if (bc->ecode == ACI_GATT_ATTRIBUTE_MODIFIED_VSEVT_CODE) {
            aci_gatt_attribute_modified_event_rp0 *am = (aci_gatt_attribute_modified_event_rp0 *)bc->data;
            if (am->Attr_Handle == s_ch_cfg + 1U && am->Attr_Data_Length == sizeof(AppCfg_t)) {
                memcpy(g_ble_cfg_buf, am->Attr_Data, sizeof(AppCfg_t));
                g_ble_cfg_written = 1U;
            } else if (am->Attr_Handle == s_ch_cmd + 1U && am->Attr_Data_Length >= 1U) {
                g_ble_cmd = am->Attr_Data[0];
            }
        }
        break;
    }
    default:
        break;
    }
    param->status = HCI_TL_UserEventFlow_Enable;
}

static void _SysEvtHandler(void *pPayload)
{
    TL_AsynchEvt_t *evt = (TL_AsynchEvt_t *)(((tSHCI_UserEvtRxParam *)pPayload)->pckt->evtserial.evt.payload);
    if (evt->subevtcode == SHCI_SUB_EVT_CODE_READY) {
        g_ble_cpu2_ready_kind = ((SHCI_C2_Ready_Evt_t *)evt->payload)->sysevt_ready_rsp;
        s_cpu2_ready = 1U;
    }
}

void hci_notify_asynch_evt(void *p)  { (void)p; s_hci_evt_pending = 1U; }
void shci_notify_asynch_evt(void *p) { (void)p; s_shci_evt_pending = 1U; }

/* Blocking command-response waits (CPU2 answers in a few ms; IWDG covers a dead CPU2). */
void hci_cmd_resp_wait(uint32_t t)      { (void)t; UTIL_SEQ_WaitEvt(1U << CFG_IDLEEVT_HCI_CMD_EVT_RSP_ID); }
void hci_cmd_resp_release(uint32_t f)   { (void)f; UTIL_SEQ_SetEvt(1U << CFG_IDLEEVT_HCI_CMD_EVT_RSP_ID); }
void shci_cmd_resp_wait(uint32_t t)     { (void)t; UTIL_SEQ_WaitEvt(1U << CFG_IDLEEVT_SYSTEM_HCI_CMD_EVT_RSP_ID); }
void shci_cmd_resp_release(uint32_t f)  { (void)f; UTIL_SEQ_SetEvt(1U << CFG_IDLEEVT_SYSTEM_HCI_CMD_EVT_RSP_ID); }
void UTIL_SEQ_Idle(void) {}
