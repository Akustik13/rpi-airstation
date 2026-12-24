/* Low power: Stop1 between events, CPU1/CPU2 clock hand-over per ST (AN5289,
 * NUCLEO-WB15CC BLE_p2pServer stm32_lpm_if.c): HSEM 3 guards RCC, HSEM 4 tells
 * whether CPU2 may still need HSE. Wake-up time base: RTC on LSE. */
#include "power.h"
#include "main.h"
#include "app_conf.h"
#include "stm32wbxx_ll_system.h"
#include "stm32wbxx_ll_hsem.h"
#include "stm32wbxx_ll_pwr.h"
#include "stm32wbxx_ll_rcc.h"
#include "stm32wbxx_ll_cortex.h"

#define SEM_RCC         3U   /* CFG_HW_RCC_SEMID */
#define SEM_STOP_ENTRY  4U   /* CFG_HW_ENTRY_STOP_MODE_SEMID */
#define RTC_SYNC_DIV    2048U
#define DAY_MS          86400000UL
#define MAX_SLEEP_MS    20000U
#define NAP_MIN_MS      3U       /* shorter waits stay awake: waking costs about as much */

extern uint8_t BLE_StackRunning(void);

RTC_HandleTypeDef hrtc;
volatile uint32_t g_pwr_stop_count;
volatile uint32_t g_pwr_stop_ms;

void HAL_RTC_MspInit(RTC_HandleTypeDef *h)
{
    (void)h;
    RCC_PeriphCLKInitTypeDef clk = {0};
    clk.PeriphClockSelection = RCC_PERIPHCLK_RTC;
    clk.RTCClockSelection    = RCC_RTCCLKSOURCE_LSE;
    HAL_RCCEx_PeriphCLKConfig(&clk);
    __HAL_RCC_RTC_ENABLE();
    __HAL_RCC_RTCAPB_CLK_ENABLE();
}

static uint8_t s_smps;      /* SMPS on (silicon rev Z): adverts cost about 70 % */

void Power_Init(void)
{
    hrtc.Instance            = RTC;
    hrtc.Init.HourFormat     = RTC_HOURFORMAT_24;
    hrtc.Init.AsynchPrediv   = 15U;                 /* 32768/16 = 2048 Hz sub-seconds */
    hrtc.Init.SynchPrediv    = RTC_SYNC_DIV - 1U;   /* 1 Hz calendar */
    hrtc.Init.OutPut         = RTC_OUTPUT_DISABLE;
    hrtc.Init.OutPutPolarity = RTC_OUTPUT_POLARITY_HIGH;
    hrtc.Init.OutPutRemap    = RTC_OUTPUT_REMAP_NONE;
    hrtc.Init.OutPutType     = RTC_OUTPUT_TYPE_OPENDRAIN;
    (void)HAL_RTC_Init(&hrtc);
    HAL_RTCEx_EnableBypassShadow(&hrtc);
    HAL_NVIC_SetPriority(RTC_WKUP_IRQn, 0, 0);
    HAL_NVIC_EnableIRQ(RTC_WKUP_IRQn);

#if CFG_USE_SMPS
    /* SMPS (inductor inside the WB1M module): adverts 25 instead of 36 uC, tag 76 instead of 86 uA (PPK2).
     * 1.7 V keeps the full +6 dBm (DS13258 Table 27); 1.4 V limits TX to about +3.7 dBm.
     * ES0557 2.3.7 (SMPS only with Stop0/Run) applies to silicon rev B (REV_ID 0x2000): LDO there. */
    if (LL_DBGMCU_GetRevisionID() >= 0x2001U) {
        LL_PWR_SMPS_SetStartupCurrent(LL_PWR_SMPS_STARTUP_CURRENT_80MA);
        LL_PWR_SMPS_SetOutputVoltageLevel(LL_PWR_SMPS_OUTPUT_VOLTAGE_1V70);
        LL_PWR_SMPS_Enable();
        s_smps = 1U;
    }
#endif
    LL_RCC_SetClkAfterWakeFromStop(LL_RCC_STOP_WAKEUPCLOCK_HSI);
    LL_C2_PWR_SetPowerMode(LL_PWR_MODE_SHUTDOWN);   /* CPU2 reset value before C2BOOT */
#ifndef DEBUG_LOW_POWER
    CLEAR_BIT(DBGMCU->CR, DBGMCU_CR_DBG_SLEEP | DBGMCU_CR_DBG_STOP | DBGMCU_CR_DBG_STANDBY);
#else
    SET_BIT(DBGMCU->CR, DBGMCU_CR_DBG_SLEEP | DBGMCU_CR_DBG_STOP);  /* keep SWD alive (higher current) */
#endif
}

uint8_t Power_Smps(void) { return s_smps; }

static uint32_t _bcd(uint32_t v) { return (v >> 4) * 10U + (v & 0x0FU); }

/* ms since midnight from RTC (shadow registers bypassed) */
static uint32_t _rtc_ms(void)
{
    uint32_t ssr, tr, ssr2;
    do { ssr = RTC->SSR; tr = RTC->TR; ssr2 = RTC->SSR; } while (ssr != ssr2);
    uint32_t s = _bcd((tr >> 16) & 0x3FU) * 3600U + _bcd((tr >> 8) & 0x7FU) * 60U + _bcd(tr & 0x7FU);
    return s * 1000U + ((RTC_SYNC_DIV - 1U - ssr) * 1000U) / RTC_SYNC_DIV;
}

static void _switch_on_hsi(void)
{
    LL_RCC_HSI_Enable();
    while (!LL_RCC_HSI_IsReady()) { }
    LL_RCC_SetSysClkSource(LL_RCC_SYS_CLKSOURCE_HSI);
    LL_RCC_SetSMPSClockSource(LL_RCC_SMPS_CLKSOURCE_HSI);
    while (LL_RCC_GetSysClkSource() != LL_RCC_SYS_CLKSOURCE_STATUS_HSI) { }
}

static void _enter_low_power(void)
{
    while (LL_HSEM_1StepLock(HSEM, SEM_RCC)) { }
    if (!LL_HSEM_1StepLock(HSEM, SEM_STOP_ENTRY)) {
        if (LL_PWR_IsActiveFlag_C2DS() || LL_PWR_IsActiveFlag_C2SB()) {
            LL_HSEM_ReleaseLock(HSEM, SEM_STOP_ENTRY, 0U);
            _switch_on_hsi();
            __HAL_FLASH_SET_LATENCY(FLASH_LATENCY_0);
        }
    } else {
        _switch_on_hsi();
        __HAL_FLASH_SET_LATENCY(FLASH_LATENCY_0);
    }
    LL_HSEM_ReleaseLock(HSEM, SEM_RCC, 0U);
}

static void _exit_low_power(void)
{
    LL_HSEM_ReleaseLock(HSEM, SEM_STOP_ENTRY, 0U);
    while (LL_HSEM_1StepLock(HSEM, SEM_RCC)) { }
    if (LL_RCC_GetSysClkSource() == LL_RCC_SYS_CLKSOURCE_STATUS_HSI) {
        LL_RCC_HSE_Enable();
        __HAL_FLASH_SET_LATENCY(FLASH_LATENCY_1);
        while (__HAL_FLASH_GET_LATENCY() != FLASH_LATENCY_1) { }
        while (!LL_RCC_HSE_IsReady()) { }
        LL_RCC_SetSysClkSource(LL_RCC_SYS_CLKSOURCE_HSE);
        while (LL_RCC_GetSysClkSource() != LL_RCC_SYS_CLKSOURCE_STATUS_HSE) { }
    }
    LL_HSEM_ReleaseLock(HSEM, SEM_RCC, 0U);
}

static void _adc_off(void)
{
    __HAL_RCC_ADC_CLK_ENABLE();
    CLEAR_BIT(ADC1_COMMON->CCR, ADC_CCR_VREFEN | ADC_CCR_TSEN);
    if ((ADC1->CR & ADC_CR_ADEN) == 0U) CLEAR_BIT(ADC1->CR, ADC_CR_ADVREGEN);
    __HAL_RCC_ADC_CLK_DISABLE();
}

/* Stop1 for up to ms, woken by the RTC or any interrupt; work: give up when an ISR queued work */
static void _stop1(uint32_t ms, uint8_t work)
{
    uint32_t ticks = (ms * 2048U) / 1000U;
    if (HAL_RTCEx_SetWakeUpTimer_IT(&hrtc, ticks - 1U, RTC_WAKEUPCLOCK_RTCCLK_DIV16) != HAL_OK) {
        __WFI();
        return;
    }
    _adc_off();
    uint32_t t0 = _rtc_ms();

    __disable_irq();               /* ISRs run after clocks are restored */
    if (work && Power_WorkPending()) {     /* an ISR queued work after the main loop looked */
        __enable_irq();
        (void)HAL_RTCEx_DeactivateWakeUpTimer(&hrtc);
        return;
    }
    HAL_SuspendTick();
    _enter_low_power();
    LL_PWR_SetPowerMode(LL_PWR_MODE_STOP1);
    LL_LPM_EnableDeepSleep();
    __DSB();
    __WFI();
    LL_LPM_EnableSleep();
    _exit_low_power();
    HAL_ResumeTick();
    __enable_irq();

    (void)HAL_RTCEx_DeactivateWakeUpTimer(&hrtc);
    uint32_t el = (_rtc_ms() + DAY_MS - t0) % DAY_MS;
    if (el > ms + 1000U) el = ms;  /* RTC glitch guard */
    uwTick += el;
    g_pwr_stop_count++;
    g_pwr_stop_ms += el;
}

void Power_Sleep(uint32_t ms)
{
    if (ms > MAX_SLEEP_MS) ms = MAX_SLEEP_MS;
    if ((ms * 2048U) / 1000U < 4U) { __WFI(); return; }
    _stop1(ms, 1U);
}

/* fw 2.4: waits of a sensor conversion (BME68x heater 100 ms, AHT10 80 ms) and of the radio before a
 * flash erase used to run the CPU at 4.4 mA; now Stop1 in between. Queued work waits as it did. */
void Power_Nap(uint32_t ms)
{
    uint32_t t0 = HAL_GetTick();
    for (;;) {
        uint32_t el = HAL_GetTick() - t0;
        if (el >= ms) return;
        uint32_t left = ms - el;
        if (left < NAP_MIN_MS || !BLE_StackRunning()) { HAL_Delay(left); return; }
        _stop1(left, 0U);
    }
}

#ifdef TEST_FLOOR
/* Bench build only: Standby for ms (< IWDG 30 s), woken by the RTC = a reset with C1SBF set.
 * SYSCLK is undivided HSE, so ES0557 2.3.12 does not apply. */
void Power_Standby(uint32_t ms)
{
    (void)HAL_RTCEx_SetWakeUpTimer_IT(&hrtc, (ms * 2048U) / 1000U - 1U, RTC_WAKEUPCLOCK_RTCCLK_DIV16);
    _adc_off();
    HAL_PWREx_EnableInternalWakeUpLine();
    LL_PWR_ClearFlag_WU();
    __disable_irq();
    LL_PWR_SetPowerMode(LL_PWR_MODE_STANDBY);
    LL_LPM_EnableDeepSleep();
    __DSB();
    __WFI();
    NVIC_SystemReset();
}
#endif

void RTC_WKUP_IRQHandler(void) { HAL_RTCEx_WakeUpTimerIRQHandler(&hrtc); }
