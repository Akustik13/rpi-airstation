#include "led.h"
#include "main.h"

static uint32_t s_next;            /* tick of the next toggle */
static uint8_t  s_left;            /* flashes still to start (pattern), 0 = idle when off */
static uint8_t  s_on;
static uint16_t s_on_ms, s_off_ms;

void LED_Init(void) { LED_Set(0U); }

static uint32_t s_on_since, s_on_total;   /* LED on time for the battery model */
static uint8_t  s_lit;

void LED_Set(uint8_t on)
{
    HAL_GPIO_WritePin(LED_PORT, LED_PIN, on ? GPIO_PIN_SET : GPIO_PIN_RESET);
    if (on && !s_lit) s_on_since = HAL_GetTick();
    else if (!on && s_lit) s_on_total += HAL_GetTick() - s_on_since;
    s_lit = on ? 1U : 0U;
}

uint32_t LED_OnMs(void) { return s_on_total + (s_lit ? HAL_GetTick() - s_on_since : 0U); }

void LED_BlinkBlocking(uint8_t n, uint16_t on_ms, uint16_t off_ms)
{
    for (uint8_t i = 0U; i < n; i++) {
        LED_Set(1U); HAL_Delay(on_ms);
        LED_Set(0U); HAL_Delay(off_ms);
    }
}

void LED_Pattern(uint8_t n, uint16_t on_ms, uint16_t off_ms)
{
    if (!n) return;
    s_on_ms = on_ms; s_off_ms = off_ms;
    s_left = (uint8_t)(n - 1U);
    s_on = 1U;
    LED_Set(1U);
    s_next = HAL_GetTick() + on_ms;
}

void LED_Pulse(uint16_t ms) { LED_Pattern(1U, ms, 0U); }

uint32_t LED_MsToNextEvent(void)
{
    if (!s_on && !s_left) return 0xFFFFFFFFUL;
    int32_t d = (int32_t)(s_next - HAL_GetTick());
    return d > 0 ? (uint32_t)d : 0U;
}

void LED_Tick(void)
{
    if ((!s_on && !s_left) || (int32_t)(HAL_GetTick() - s_next) < 0) return;
    if (s_on) {
        LED_Set(0U); s_on = 0U;
        s_next = HAL_GetTick() + s_off_ms;
    } else {
        LED_Set(1U); s_on = 1U; s_left--;
        s_next = HAL_GetTick() + s_on_ms;
    }
}
