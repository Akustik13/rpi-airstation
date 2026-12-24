#pragma once
#include <stdint.h>
void Power_Init(void);
/* Sleep up to ms (capped at 20 s for the IWDG) in Stop1 — the deepest Stop mode
 * of STM32WB15/WB1M. Any interrupt (RTC, IPCC from CPU2, EXTI) wakes earlier.
 * HAL tick is advanced by the real elapsed time measured with the RTC. */
void Power_Sleep(uint32_t ms);
/* Wait at least ms, in Stop1 while the radio runs (fw 2.4); other wake-ups go back to sleep. */
void Power_Nap(uint32_t ms);
uint8_t Power_Smps(void);
#ifdef TEST_FLOOR
void Power_Standby(uint32_t ms);
#endif
/* provided by the application: 1 = do not enter Stop (work queued by an ISR) */
uint8_t Power_WorkPending(void);
extern volatile uint32_t g_pwr_stop_count;
extern volatile uint32_t g_pwr_stop_ms;
