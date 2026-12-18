#include "led.h"
#include "main.h"

static uint32_t s_off_at;
static uint8_t  s_pulse;

void LED_Init(void) { LED_Set(0U); }

void LED_Set(uint8_t on)
{
    HAL_GPIO_WritePin(LED_PORT, LED_PIN, on ? GPIO_PIN_SET : GPIO_PIN_RESET);
}

void LED_BlinkBlocking(uint8_t n, uint16_t on_ms, uint16_t off_ms)
{
    for (uint8_t i = 0U; i < n; i++) {
        LED_Set(1U); HAL_Delay(on_ms);
        LED_Set(0U); HAL_Delay(off_ms);
    }
}

void LED_Pulse(uint16_t ms)
{
    LED_Set(1U);
    s_off_at = HAL_GetTick() + ms;
    s_pulse  = 1U;
}

uint32_t LED_MsToNextEvent(void)
{
    if (!s_pulse) return 0xFFFFFFFFUL;
    int32_t d = (int32_t)(s_off_at - HAL_GetTick());
    return d > 0 ? (uint32_t)d : 0U;
}

void LED_Tick(void)
{
    if (s_pulse && (int32_t)(HAL_GetTick() - s_off_at) >= 0) {
        LED_Set(0U);
        s_pulse = 0U;
    }
}
