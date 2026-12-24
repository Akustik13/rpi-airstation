/* AirSensor — STM32WB1M BLE environmental beacon for the RPi AirStation.
 *
 * Boot: LED 3× blink, sensor auto-detect (BME680/688/690/280/BMP280), BLE up,
 * connectable config window (g_cfg.conn_window_s), then BTHome-only beacon.
 * Every g_cfg.meas_period_s: measure sensor + VDD (VREFINT), refresh adverts, LED pulse.
 * Reed switch (PA0 to GND) re-opens the config window.
 */
#include "main.h"
#include "app_ble.h"
#include "cfg.h"
#include "sensor.h"
#include "vbat.h"
#include "led.h"
#include "power.h"
#include "datalog.h"
#include "health.h"
#include "otp.h"
#include "batt.h"
#include "stm32wbxx_ll_rcc.h"
#include <string.h>

I2C_HandleTypeDef  hi2c1;
static IWDG_HandleTypeDef s_iwdg;

/* Debug snapshot, read over SWD (STM32_Programmer_CLI -r32 <addr of g_dbg> 0x40) */
typedef struct {
    uint32_t magic;          /* 0xA15E5E00 | fw version */
    uint32_t uptime_s;
    uint8_t  sens_type, sens_addr, sens_chip_id, sens_variant;
    uint8_t  ble_ok, connectable, connected, meas_ok;
    int16_t  temp_c100;
    uint16_t hum_c100;
    uint32_t press_pa;
    uint32_t gas_ohm;
    uint16_t vdd_mv;
    uint8_t  batt_pct;
    uint8_t  cfg_saves;
    uint32_t meas_count;
    uint32_t log_next;       /* data logger: records written so far (seq) */
    uint32_t stop_count;     /* Stop1 entries */
    uint32_t stop_ms;        /* total time in Stop1 */
    uint32_t i2c_scan[4];    /* bitmap of responding 7-bit addresses */
    uint8_t  pwr_state;      /* health.h PWR_* */
    uint8_t  rst_cause;      /* health.h RST_* */
    uint8_t  sens_fail;      /* measurements failed in a row */
    uint8_t  wdg_resets;
} Dbg_t;
volatile Dbg_t g_dbg;

static SensData_t s_last;
static uint16_t   s_vdd_mv;
static uint32_t   s_conn_window_end;
static uint8_t    s_conn_window_open;
static volatile uint8_t s_reed_irq;
static uint8_t    s_info_sent, s_info_dirty, s_batt_pct;
static uint16_t   s_info_caps;
static uint8_t    s_info_sens = 0xFFU;   /* sensor type the info JSON was built for */
static uint32_t   s_next_rotate;
static uint32_t   s_last_log_s;
static uint8_t    s_logged_once;
static uint8_t    s_sens_fail;
static uint32_t   s_next_beat;
static uint8_t    s_was_connected;

/* economy at low supply: a LOW_* action is on (critical: all of them) */
static uint8_t _eco(uint8_t bit)
{
    uint8_t st = Health_PowerState();
    return st == PWR_CRIT || (st == PWR_LOW && (g_cfg.low_mode & bit)) ? 1U : 0U;
}

static uint32_t _period_ms(void)
{
    uint32_t p = (uint32_t)g_cfg.meas_period_s * 1000U;
    if (_eco(LOW_SLOW)) p *= 4U;
    if (Health_PowerState() == PWR_CRIT && p < 600000U) p = 600000U;
    return p;
}

uint8_t Power_WorkPending(void)
{
    return (BLE_EventsPending() || s_reed_irq || g_ble_cmd || g_ble_cfg_written || g_ble_log_req) ? 1U : 0U;
}

void HAL_GPIO_EXTI_Callback(uint16_t pin)
{
    if (pin == REED_PIN) s_reed_irq = 1U;
}

static void MX_GPIO_Init(void);
static void MX_I2C1_Init(void);
static void IWDG_Init(void);

static void _i2c_scan(void)
{
    for (uint8_t a = 0x08U; a < 0x78U; a++) {
        if (HAL_I2C_IsDeviceReady(&hi2c1, (uint16_t)(a << 1), 1U, 5U) == HAL_OK)
            g_dbg.i2c_scan[a >> 5] |= (1UL << (a & 31U));
    }
}

static void _publish(void);

/* I2C bus stuck (sensor holds SDA low after a glitch): 9 SCL pulses, then re-init */
static void _i2c_recover(void)
{
    (void)HAL_I2C_DeInit(&hi2c1);
    GPIO_InitTypeDef g = {0};
    g.Pin = GPIO_PIN_6; g.Mode = GPIO_MODE_OUTPUT_OD; g.Pull = GPIO_NOPULL; g.Speed = GPIO_SPEED_FREQ_LOW;
    HAL_GPIO_Init(GPIOB, &g);
    for (uint8_t i = 0U; i < 9U; i++) {
        HAL_GPIO_WritePin(GPIOB, GPIO_PIN_6, GPIO_PIN_RESET); HAL_Delay(1U);
        HAL_GPIO_WritePin(GPIOB, GPIO_PIN_6, GPIO_PIN_SET);   HAL_Delay(1U);
    }
    MX_I2C1_Init();
}

/* supply voltage: state with hysteresis, an event on every change, economy settings */
static void _supply(uint16_t mv, uint8_t pct)
{
    uint8_t prev = Health_PowerState(), st = Health_Power(mv);
    g_dbg.pwr_state = st;
    if (st == prev) return;
    static const uint8_t ev[3] = { EV_PWR_OK, EV_PWR_LOW, EV_PWR_CRIT };
    if (mv >= 1850U) (void)Log_Event(ev[st], mv, prev, mv, pct);   /* critical: this is the last write */
    if (prev == PWR_CRIT && Cfg_Save()) g_dbg.cfg_saves++;          /* changes made while critical */
    g_tx_cap = _eco(LOW_TX_0DBM) ? 0x19U : 0x1FU;
    BLE_ApplyRadioCfg();
    s_info_dirty = 1U;
}

static void _measure_and_publish(void)
{
    s_vdd_mv = Vbat_ReadMv();
    uint8_t pct = Batt_Pct(s_vdd_mv);
    s_batt_pct = pct;
    _supply(s_vdd_mv, pct);

    if (g_sens_type == SENS_NONE) (void)Sensor_Detect();   /* sensor plugged in later */
    (void)Sensor_Measure(&s_last, g_cfg.gas_enable && !_eco(LOW_GAS_OFF), g_cfg.heater_temp_c);
    if (s_last.gas_valid) Batt_Heater(100U);          /* sens_bme68x/69x heatr_dur */

    /* sensor watchdog: 3 failures in a row → event, bus recovery, detect again (then every 10) */
    if (g_sens_type != SENS_NONE && !s_last.valid) {
        if (s_sens_fail < 255U) s_sens_fail++;
        if (s_sens_fail == 3U || (s_sens_fail > 3U && (s_sens_fail - 3U) % 10U == 0U)) {
            if (s_sens_fail == 3U && Health_PowerState() != PWR_CRIT)
                (void)Log_Event(EV_SENS_FAIL, g_sens_type, s_sens_fail, s_vdd_mv, pct);
            _i2c_recover();
            (void)Sensor_Detect();
        }
    } else if (s_last.valid) {
        if (s_sens_fail >= 3U && Health_PowerState() != PWR_CRIT)
            (void)Log_Event(EV_SENS_OK, g_sens_type, s_sens_fail, s_vdd_mv, pct);
        s_sens_fail = 0U;
    }
    g_dbg.sens_fail = s_sens_fail;

    /* data logger: every log_period_min (half a measurement period early is fine); none when critical */
    if (g_cfg.log_period_min && Health_PowerState() != PWR_CRIT) {
        uint32_t up = Log_Uptime(), per = (uint32_t)g_cfg.log_period_min * 60U;
        if (!s_logged_once || up - s_last_log_s + g_cfg.meas_period_s / 2U >= per) {
            if (Log_Append(&s_last, s_vdd_mv, pct)) s_info_dirty = 1U;
            s_last_log_s = up; s_logged_once = 1U;
            g_dbg.log_next = Log_Next();
        }
    }
    _publish();
    /* LED: every measurement, or a double flash while something is wrong (also in economy) */
    if (g_cfg.led_mode == LED_MODE_MEAS && !_eco(LOW_LED_OFF)) LED_Pulse(30U);
    else if (g_cfg.led_mode == LED_MODE_WARN && Health_PowerState() != PWR_CRIT &&
             (Health_PowerState() == PWR_LOW || s_sens_fail >= 3U || !g_dbg.ble_ok || g_sens_type == SENS_NONE))
        LED_Pattern(2U, 40U, 160U);

    g_dbg.meas_count++;
    g_dbg.meas_ok   = s_last.valid;
    g_dbg.temp_c100 = s_last.temp_c100;
    g_dbg.hum_c100  = s_last.hum_c100;
    g_dbg.press_pa  = s_last.press_pa;
    g_dbg.gas_ohm   = s_last.gas_ohm;
    g_dbg.vdd_mv    = s_vdd_mv;
    g_dbg.batt_pct  = pct;
    g_dbg.sens_type = g_sens_type;
}

/* Build the parameter list from the last measurement, drop what send_mask excludes,
 * and refresh adverts + GATT. Also used after a settings change (no new measurement). */
static void _publish(void)
{
    MeasList_t all;
    Meas_Clear(&all);
    Meas_Add(&all, 0x01, s_batt_pct);
    Meas_Add(&all, 0x0C, s_vdd_mv);
    Meas_Add(&all, 0x15, (s_batt_pct <= g_cfg.batt_low_pct || Health_PowerState() != PWR_OK) ? 1 : 0);
    if (s_last.valid) {
        Meas_Add(&all, 0x02, s_last.temp_c100);
        if (s_last.has_hum) Meas_Add(&all, 0x03, s_last.hum_c100);
        if (!s_last.no_press) Meas_Add(&all, 0x04, (int32_t)s_last.press_pa);    /* hPa x0.01 == Pa */
        if (s_last.gas_valid) all.gas_ohm = s_last.gas_ohm;
    }
    MeasList_t m;
    Meas_Clear(&m);
    for (uint8_t i = 0U; i < all.n; i++)
        if (Param_Find(all.v[i].id)->cap & g_cfg.send_mask) Meas_Add(&m, all.v[i].id, all.v[i].raw);
    if (g_cfg.send_mask & CAP_GAS_RES) m.gas_ohm = all.gas_ohm;

    BLE_UpdateData(&m);
    BLE_UpdateLive(&s_last, s_vdd_mv);
    uint16_t avail = Meas_Caps(&all) | (g_sens_type == SENS_BME680 || g_sens_type == SENS_BME688 ||
                                        g_sens_type == SENS_BME690 ? CAP_GAS_RES : 0U);
    /* sensor swapped (same caps too: BME680/688/690, BMP280/388/581) or settings changed */
    if (!s_info_sent || s_info_caps != avail || s_info_sens != (uint8_t)g_sens_type || s_info_dirty) {
        BLE_UpdateInfo(&m, avail);
        s_info_sent = 1U; s_info_caps = avail; s_info_sens = (uint8_t)g_sens_type; s_info_dirty = 0U;
    }
}

static void _open_conn_window(void)
{
    s_conn_window_open = 1U;
    s_conn_window_end  = HAL_GetTick() + (uint32_t)g_cfg.conn_window_s * 1000U;
    BLE_SetConnectable(1U);
}

static void _handle_cfg_write(void)
{
    AppCfg_t c = g_cfg;                   /* a v1 (16-byte) write keeps the v2 fields */
    memcpy(&c, g_ble_cfg_buf, g_ble_cfg_len <= sizeof(c) ? g_ble_cfg_len : sizeof(c));
    if (c.batt_type == 0U) c.batt_type = g_cfg.batt_type;          /* older writers send 0: keep */
    else if (c.batt_type == BATT_SET_OWN) c.batt_type = BATT_OWN;
    if (c.batt_type != g_cfg.batt_type && c.batt_type <= BATT_TYPE_MAX) Batt_ApplyType(&c);
    if (c.profile != CFG_PROF_OWN && c.profile != g_cfg.profile) Cfg_ApplyProfile(&c);  /* new mode chosen */
    Cfg_Clamp(&c);
    if (c.profile != CFG_PROF_OWN && !Cfg_ProfileMatches(&c)) c.profile = CFG_PROF_OWN;   /* changed by hand */
    g_cfg = c;
    if (Health_PowerState() != PWR_CRIT && Cfg_Save()) g_dbg.cfg_saves++;   /* critical: RAM only */
    g_tx_cap = _eco(LOW_TX_0DBM) ? 0x19U : 0x1FU;
    BLE_ApplyRadioCfg();
    s_info_dirty = 1U;
    _publish();                           /* name / send_mask / battery range take effect now */
}

/* ST BLE_Ota loader (0x08000000..0x08006FFF): it boots the app when the word at app + 0x140 points
 * to this magic, and takes a new image when SRAM1 bytes 0..2 say so before a software reset.
 * RAM1 starts at 0x20000008, so the app never touches those bytes. */
#define OTA_APP_FIRST_PAGE  14U                      /* 0x08007000 */
#define OTA_APP_PAGES       28U                      /* ..0x08014FFF; the log and settings stay */
#define OTA_REBOOT_MSG      (*(volatile uint8_t *)(SRAM1_BASE + 0U))
#define OTA_FIRST_PAGE      (*(volatile uint8_t *)(SRAM1_BASE + 1U))
#define OTA_PAGES           (*(volatile uint8_t *)(SRAM1_BASE + 2U))
__attribute__((section("TAG_OTA_END"), used)) const uint32_t g_ota_magic = 0x94448A29UL;
__attribute__((section("TAG_OTA_START"), used)) const uint32_t g_ota_magic_addr = (uint32_t)&g_ota_magic;

int main(void)
{
    SCB->VTOR = 0x08007000UL;
    HAL_Init();
    __HAL_FLASH_CLEAR_FLAG(FLASH_FLAG_OPTVERR);
    BLE_SystemPreInit();
    {
        OTP_ID0_t *otp = (OTP_ID0_t *)OTP_Read(0);
        if (otp) LL_RCC_HSE_SetCapacitorTuning(otp->hse_tuning);
    }
    SystemClock_Config();
    MX_GPIO_Init();
    MX_I2C1_Init();
    Power_Init();
    Health_Init();                       /* reset cause: power, watchdog, fault... */

    g_dbg.magic = 0xA15E5E00UL | (FW_VERSION_MAJOR << 4) | FW_VERSION_MINOR;

    LED_Init();
    LED_BlinkBlocking(3U, 120U, 120U);   /* power-on indication */

    IWDG_Init();
    Cfg_Load();
    Log_Init();
    Batt_Init();

    HAL_Delay(5U);                       /* sensor power-up */
    _i2c_scan();
    (void)Sensor_Detect();
    g_dbg.sens_type    = g_sens_type;
    g_dbg.sens_addr    = g_sens_addr;
    g_dbg.sens_chip_id = g_sens_chip_id;
    g_dbg.sens_variant = g_sens_variant;

#ifdef TEST_FLOOR
    /* Bench build: no BLE stack, CPU1 in Stop1 woken every 10 s = chip + board floor.
     * 60 s phases, each starting with n short LED flashes: 1 as built, 2 PB1 (light sensor
     * enable on the TX_Beacon PCB) driven low, 3 also LSE drive low, 4 also the debug pins
     * (PA13/PA14/PA15/PB3) analog, 5 also the TX_Beacon-only pins (PA0/PA2/PA3/PB4/PB5) analog,
     * 6 Standby for 20 s (chip about 0.6 uA: the rest is board and sensor leakage).
     * Then into the OTA loader (a reset, so SWD is back), so the tag can be updated over
     * Bluetooth again (no upload in 3 min: back here). */
    if (__HAL_PWR_GET_FLAG(PWR_FLAG_SB) != 0U) {   /* back from phase 6: straight to the loader */
        LL_PWR_ClearFlag_C1STOP_C1STB();
        goto floor_done;
    }
    for (uint8_t ph = 1U; ph <= 6U; ph++) {
        if (ph == 2U) {
            GPIO_InitTypeDef g = {0};
            HAL_GPIO_WritePin(GPIOB, GPIO_PIN_1, GPIO_PIN_RESET);
            g.Pin = GPIO_PIN_1; g.Mode = GPIO_MODE_OUTPUT_PP; g.Pull = GPIO_NOPULL; g.Speed = GPIO_SPEED_FREQ_LOW;
            HAL_GPIO_Init(GPIOB, &g);
        }
        if (ph == 3U) { HAL_PWR_EnableBkUpAccess(); __HAL_RCC_LSEDRIVE_CONFIG(RCC_LSEDRIVE_LOW); }
        if (ph == 4U) {
            HAL_GPIO_DeInit(GPIOA, GPIO_PIN_13 | GPIO_PIN_14 | GPIO_PIN_15);
            HAL_GPIO_DeInit(GPIOB, GPIO_PIN_3);
        }
        if (ph == 5U) {
            HAL_NVIC_DisableIRQ(EXTI0_IRQn);
            HAL_GPIO_DeInit(GPIOA, GPIO_PIN_0 | GPIO_PIN_2 | GPIO_PIN_3);
            HAL_GPIO_DeInit(GPIOB, GPIO_PIN_4 | GPIO_PIN_5);
        }
        for (uint8_t i = 0U; i < ph; i++) {
            HAL_GPIO_WritePin(GPIOB, GPIO_PIN_0, GPIO_PIN_SET); HAL_Delay(5U);
            HAL_GPIO_WritePin(GPIOB, GPIO_PIN_0, GPIO_PIN_RESET); HAL_Delay(100U);
        }
        if (ph == 6U) { HAL_IWDG_Refresh(&s_iwdg); Power_Standby(20000U); }
        for (uint8_t i = 0U; i < 6U; i++) { HAL_IWDG_Refresh(&s_iwdg); Power_Sleep(10000U); }
    }
floor_done:
    OTA_REBOOT_MSG = 1U;
    OTA_FIRST_PAGE = OTA_APP_FIRST_PAGE;
    OTA_PAGES      = OTA_APP_PAGES;
    Health_Reset(RST_OTA);
#endif

    __HAL_RCC_HSEM_CLK_ENABLE();
    HAL_NVIC_SetPriority(HSEM_IRQn, 0, 0);
    HAL_NVIC_EnableIRQ(HSEM_IRQn);

    g_dbg.ble_ok = BLE_Init();
    HAL_IWDG_Refresh(&s_iwdg);
    if (g_dbg.ble_ok) Health_BleOk();
    g_dbg.rst_cause  = Health_Cause();
    g_dbg.wdg_resets = Health_Count(0);
    {   /* every boot starts the log with a reset event: why, and the fault address if any */
        uint16_t mv = Vbat_ReadMv();
        if (!g_cfg.vcrit_mv || mv >= g_cfg.vcrit_mv)
            (void)Log_Event(EV_RESET, Health_Cause(), Health_CausePc() & 0xFFFFFFUL, mv, Batt_Pct(mv));
    }

    _measure_and_publish();
    {
        static uint8_t page[LOG_PAGE_MAX];
        BLE_LogRespond(page, Log_BuildPage(Log_First(), page));
    }
    if (g_cfg.conn_mode == 1U) BLE_SetConnectable(1U);
    else _open_conn_window();

    uint32_t last_meas = HAL_GetTick();

    for (;;) {
        HAL_IWDG_Refresh(&s_iwdg);
        BLE_Process();
        Log_Tick();
        uint32_t now = HAL_GetTick();

        if (g_ble_log_req) {                   /* reader set the cursor (and maybe the clock) */
            static uint8_t page[LOG_PAGE_MAX];
            if (g_ble_log_unix) Log_SetTime(g_ble_log_unix);
            BLE_LogRespond(page, Log_BuildPage(g_ble_log_from, page));
        }

        /* reed switch (EXTI falling edge, wakes from Stop): still closed after 50 ms → config window */
        if (s_reed_irq) {
            s_reed_irq = 0U;
            HAL_Delay(50U);
            if (HAL_GPIO_ReadPin(REED_PORT, REED_PIN) == GPIO_PIN_RESET) {
                _open_conn_window();
                if (g_cfg.led_mode != LED_MODE_OFF) LED_Pulse(300U);
            }
            now = HAL_GetTick();
        }

        /* config window expiry */
        if (s_conn_window_open && g_cfg.conn_mode == 0U && !BLE_IsConnected() &&
            (int32_t)(now - s_conn_window_end) >= 0) {
            s_conn_window_open = 0U;
            BLE_SetConnectable(0U);
        }

        if (g_ble_cfg_written) {
            g_ble_cfg_written = 0U;
            _handle_cfg_write();
            if (g_cfg.conn_mode == 1U) BLE_SetConnectable(1U);
        }

        if (g_ble_cmd) {
            uint8_t cmd = g_ble_cmd;
            g_ble_cmd = 0U;
            switch (cmd) {
            case BLE_CMD_MEASURE_NOW: last_meas = now - _period_ms(); break;
            case BLE_CMD_REBOOT:      BLE_Disconnect(); HAL_Delay(200U); Health_Reset(RST_CMD); break;
            case BLE_CMD_FACTORY_RESET:
                Cfg_Defaults(&g_cfg);
                if (Health_PowerState() != PWR_CRIT && Cfg_Save()) g_dbg.cfg_saves++;
                BLE_ApplyRadioCfg();
                s_info_dirty = 1U;
                _publish();
                break;
            case BLE_CMD_LOG_CLEAR:
                if (Health_PowerState() != PWR_CRIT) (void)Log_Clear();
                s_info_dirty = 1U;
                _publish();
                break;
            case BLE_CMD_OTA:                   /* into the BLE_Ota loader; it erases the app only once an upload starts */
                BLE_Disconnect(); HAL_Delay(200U);
                OTA_REBOOT_MSG    = 1U;         /* CFG_REBOOT_ON_BLE_OTA_APP */
                OTA_FIRST_PAGE    = OTA_APP_FIRST_PAGE;
                OTA_PAGES         = OTA_APP_PAGES;
                Health_Reset(RST_OTA);
                break;
            case BLE_CMD_BATT_NEW:              /* fresh battery: charge used back to 0 */
                Batt_New();
                s_info_dirty = 1U;
                _measure_and_publish();
                break;
            case BLE_CMD_BATT_SAME:
                Batt_Ack();
                s_info_dirty = 1U;
                _publish();
                break;
            case BLE_CMD_IDENTIFY:              /* "find me": 10 s of flashing */
                LED_Pattern(25U, 200U, 200U);
                break;
            case BLE_CMD_TEST_WDG:
                BLE_Disconnect(); HAL_Delay(200U);
                for (;;) { }                    /* no refresh: IWDG resets, next boot logs "watchdog" */
            case BLE_CMD_END_CONFIG:
                s_conn_window_end = now;
                BLE_Disconnect();
                break;
            default:
                if (cmd >= BLE_CMD_BATT_LEFT0 && cmd <= BLE_CMD_BATT_LEFT0 + 10U) {
                    Batt_SetLeft((uint8_t)((cmd - BLE_CMD_BATT_LEFT0) * 10U));
                    s_info_dirty = 1U;
                    _measure_and_publish();
                }
                break;
            }
        }

        /* BLE watchdog: the stack did not start → reboot, backing off 1, 2, 4 … 64 min */
        if (!g_dbg.ble_ok) {
            uint8_t f = Health_BleFails();
            if (now >= (60000UL << (f < 6U ? f : 6U))) Health_Reset(RST_BLE);
        }

        if ((now - last_meas) >= _period_ms()) {
            last_meas = now;
            _measure_and_publish();
        }

        /* more objects than one advert holds: rotate the parts every 2 s */
        if (BLE_AdvParts() > 1U && (int32_t)(now - s_next_rotate) >= 0) {
            BLE_RotateAdv();
            s_next_rotate = now + 2000U;
        }

        /* station / app connected: short double flash (modes that flash in operation) */
        if (BLE_IsConnected() && !s_was_connected &&
            (g_cfg.led_mode == LED_MODE_MEAS || g_cfg.led_mode == LED_MODE_BEAT) && !_eco(LOW_LED_OFF))
            LED_Pattern(2U, 30U, 90U);
        s_was_connected = BLE_IsConnected();

        /* heartbeat: a short flash every 5 s */
        if (g_cfg.led_mode == LED_MODE_BEAT && !_eco(LOW_LED_OFF)) {
            if ((int32_t)(now - s_next_beat) >= 0) {
                if (LED_MsToNextEvent() == 0xFFFFFFFFUL) LED_Pulse(15U);
                s_next_beat = now + 5000U;
            }
        }
        LED_Tick();
        Batt_Tick(HAL_GetTick(), BLE_IsConnected());
        if (Batt_HourTick()) s_info_dirty = 1U;          /* new average: info JSON with the next measurement */
        if (Health_PowerState() != PWR_CRIT) (void)Batt_Save(0U);
        g_dbg.uptime_s    = now / 1000U;
        g_dbg.connectable = BLE_IsConnectable();
        g_dbg.connected   = BLE_IsConnected();
        g_dbg.stop_count  = g_pwr_stop_count;
        g_dbg.stop_ms     = g_pwr_stop_ms;

        /* sleep until the next scheduled job */
        now = HAL_GetTick();
        uint32_t period = _period_ms();
        int32_t  dt = (int32_t)(last_meas + period - now);
        uint32_t sleep_ms = dt > 0 ? (uint32_t)dt : 0U;
        if (s_conn_window_open && g_cfg.conn_mode == 0U) {
            int32_t w = (int32_t)(s_conn_window_end - now);
            uint32_t wm = w > 0 ? (uint32_t)w : 0U;
            if (wm < sleep_ms) sleep_ms = wm;
        }
        if (BLE_AdvParts() > 1U) {
            int32_t r = (int32_t)(s_next_rotate - now);
            uint32_t rm = r > 0 ? (uint32_t)r : 0U;
            if (rm < sleep_ms) sleep_ms = rm;
        }
        uint32_t lm = LED_MsToNextEvent();
        if (lm < sleep_ms) sleep_ms = lm;
        if (g_cfg.led_mode == LED_MODE_BEAT && !_eco(LOW_LED_OFF)) {
            int32_t b = (int32_t)(s_next_beat - now);
            uint32_t bm = b > 0 ? (uint32_t)b : 0U;
            if (bm < sleep_ms) sleep_ms = bm;
        }

        if (Power_WorkPending() || sleep_ms == 0U) continue;
        if (BLE_IsConnected()) __WFI();          /* short config sessions: plain Sleep */
        else Power_Sleep(sleep_ms);
    }
}

/* ── clocks: HSE 32 MHz SYSCLK, LSE for RF wake-up, as required by CPU2 ── */
void SystemClock_Config(void)
{
    RCC_OscInitTypeDef       osc    = {0};
    RCC_ClkInitTypeDef       clk    = {0};
    RCC_PeriphCLKInitTypeDef periph = {0};

    HAL_PWR_EnableBkUpAccess();
    __HAL_RCC_LSEDRIVE_CONFIG(RCC_LSEDRIVE_LOW);    /* -0.22 uA in sleep (PPK2); LSE starts fine */

    osc.OscillatorType = RCC_OSCILLATORTYPE_HSE | RCC_OSCILLATORTYPE_LSE;
    osc.HSEState       = RCC_HSE_ON;
    osc.LSEState       = RCC_LSE_ON;
    osc.PLL.PLLState   = RCC_PLL_NONE;
    HAL_RCC_OscConfig(&osc);

    clk.ClockType      = RCC_CLOCKTYPE_HCLK4 | RCC_CLOCKTYPE_HCLK2 | RCC_CLOCKTYPE_HCLK |
                         RCC_CLOCKTYPE_SYSCLK | RCC_CLOCKTYPE_PCLK1 | RCC_CLOCKTYPE_PCLK2;
    clk.SYSCLKSource   = RCC_SYSCLKSOURCE_HSE;
    clk.AHBCLKDivider  = RCC_SYSCLK_DIV1;
    clk.APB1CLKDivider = RCC_HCLK_DIV1;
    clk.APB2CLKDivider = RCC_HCLK_DIV1;
    clk.AHBCLK2Divider = RCC_SYSCLK_DIV1;
    clk.AHBCLK4Divider = RCC_SYSCLK_DIV1;
    HAL_RCC_ClockConfig(&clk, FLASH_LATENCY_1);

    periph.PeriphClockSelection   = RCC_PERIPHCLK_SMPS | RCC_PERIPHCLK_RFWAKEUP;
    periph.RFWakeUpClockSelection = RCC_RFWKPCLKSOURCE_LSE;
    periph.SmpsClockSelection     = RCC_SMPSCLKSOURCE_HSE;
    periph.SmpsDivSelection       = RCC_SMPSCLKDIV_RANGE1;
    HAL_RCCEx_PeriphCLKConfig(&periph);
}

/* Board GPIO. RF-stage pins of the TX_Beacon PCB are parked off; the divider
 * enable (PB4) is held HIGH = divider off, because VDD is taken from VREFINT. */
static void MX_GPIO_Init(void)
{
    GPIO_InitTypeDef g = {0};
    __HAL_RCC_GPIOA_CLK_ENABLE();
    __HAL_RCC_GPIOB_CLK_ENABLE();

    /* outputs low: LED PB0, TX_EN PB5 */
    HAL_GPIO_WritePin(GPIOB, GPIO_PIN_0 | GPIO_PIN_5, GPIO_PIN_RESET);
    g.Pin = GPIO_PIN_0 | GPIO_PIN_5; g.Mode = GPIO_MODE_OUTPUT_PP; g.Pull = GPIO_NOPULL; g.Speed = GPIO_SPEED_FREQ_LOW;
    HAL_GPIO_Init(GPIOB, &g);

    /* PB4 battery divider enable: HIGH = off */
    HAL_GPIO_WritePin(GPIOB, GPIO_PIN_4, GPIO_PIN_SET);
    g.Pin = GPIO_PIN_4;
    HAL_GPIO_Init(GPIOB, &g);

    /* PA3 accel supply ON: an unpowered LIS2DW12 would load the shared I2C bus.
     * After power-up it sits in power-down mode (~50 nA). */
    HAL_GPIO_WritePin(ACCEL_VDD_PORT, ACCEL_VDD_PIN, GPIO_PIN_SET);
    g.Pin = ACCEL_VDD_PIN;
    HAL_GPIO_Init(ACCEL_VDD_PORT, &g);

    /* PA2 accel INT1: input pull-down */
    g.Pin = GPIO_PIN_2; g.Mode = GPIO_MODE_INPUT; g.Pull = GPIO_PULLDOWN;
    HAL_GPIO_Init(GPIOA, &g);

    /* PA0 reed switch: pull-up, active LOW, EXTI falling edge (wakes from Stop) */
    g.Pin = REED_PIN; g.Mode = GPIO_MODE_IT_FALLING; g.Pull = GPIO_PULLUP;
    HAL_GPIO_Init(REED_PORT, &g);
    HAL_NVIC_SetPriority(EXTI0_IRQn, 3, 0);
    HAL_NVIC_EnableIRQ(EXTI0_IRQn);
    /* PA1/PA4/PA6/PA8/PB8 (RF stage) stay in reset state = analog / Hi-Z */
}

static void MX_I2C1_Init(void)
{
    GPIO_InitTypeDef g = {0};
    g.Pin = GPIO_PIN_6 | GPIO_PIN_7; g.Mode = GPIO_MODE_AF_OD; g.Pull = GPIO_NOPULL;
    g.Speed = GPIO_SPEED_FREQ_LOW; g.Alternate = GPIO_AF4_I2C1;
    HAL_GPIO_Init(GPIOB, &g);
    __HAL_RCC_I2C1_CLK_ENABLE();

    hi2c1.Instance              = I2C1;
    hi2c1.Init.Timing           = 0x30201F2DU;   /* ~100 kHz @ 32 MHz PCLK1 */
    hi2c1.Init.AddressingMode   = I2C_ADDRESSINGMODE_7BIT;
    hi2c1.Init.DualAddressMode  = I2C_DUALADDRESS_DISABLE;
    hi2c1.Init.OwnAddress2Masks = I2C_OA2_NOMASK;
    hi2c1.Init.GeneralCallMode  = I2C_GENERALCALL_DISABLE;
    hi2c1.Init.NoStretchMode    = I2C_NOSTRETCH_DISABLE;
    if (HAL_I2C_Init(&hi2c1) != HAL_OK) Error_Handler();
    HAL_I2CEx_ConfigAnalogFilter(&hi2c1, I2C_ANALOGFILTER_ENABLE);
    HAL_I2CEx_ConfigDigitalFilter(&hi2c1, 0U);
}

static void IWDG_Init(void)
{
    s_iwdg.Instance       = IWDG;
    s_iwdg.Init.Prescaler = IWDG_PRESCALER_256;   /* 32 kHz / 256 = 125 Hz */
    s_iwdg.Init.Window    = IWDG_WINDOW_DISABLE;
    s_iwdg.Init.Reload    = 3750U;                /* 30 s */
    (void)HAL_IWDG_Init(&s_iwdg);
}

void Error_Handler(void)
{
    __disable_irq();
    if (!Health_Marked()) Health_FaultPc((uint32_t)__builtin_return_address(0));
    for (uint32_t n = 0; n < 20U; n++) {
        HAL_GPIO_TogglePin(LED_PORT, LED_PIN);
        for (volatile uint32_t i = 0; i < 400000UL; i++) { }
    }
    NVIC_SystemReset();
}
