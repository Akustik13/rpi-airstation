#pragma once
#include <stdint.h>
void LED_Init(void);
void LED_Set(uint8_t on);
void LED_BlinkBlocking(uint8_t n, uint16_t on_ms, uint16_t off_ms);
void LED_Pulse(uint16_t ms);   /* non-blocking, finished by LED_Tick() */
void LED_Tick(void);
uint32_t LED_MsToNextEvent(void);   /* 0xFFFFFFFF if idle */
