#pragma once
#include <stdint.h>

/* led_mode (config byte 1) */
#define LED_MODE_OFF      0U   /* only the 3 flashes at power-up */
#define LED_MODE_MEAS     1U   /* + flash on every measurement */
#define LED_MODE_BOOT     2U   /* only at power-up and the magnet / config window */
#define LED_MODE_WARN     3U   /* double flash on a measurement while something is wrong (low supply, sensor) */
#define LED_MODE_BEAT     4U   /* short flash every 5 s: the tag is alive (uses the most power) */
#define LED_MODE_MAX      4U

void LED_Init(void);
void LED_Set(uint8_t on);
void LED_BlinkBlocking(uint8_t n, uint16_t on_ms, uint16_t off_ms);
void LED_Pulse(uint16_t ms);                                   /* non-blocking, finished by LED_Tick() */
void LED_Pattern(uint8_t n, uint16_t on_ms, uint16_t off_ms);  /* n flashes, non-blocking */
void LED_Tick(void);
uint32_t LED_MsToNextEvent(void);   /* 0xFFFFFFFF if idle */
