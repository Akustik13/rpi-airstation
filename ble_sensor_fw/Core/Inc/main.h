#pragma once
#include "stm32wbxx_hal.h"

/* Board (TX_Beacon PCB, STM32WB1MMC module) */
#define LED_PORT        GPIOB
#define LED_PIN         GPIO_PIN_0      /* HIGH = on */
#define REED_PORT       GPIOA
#define REED_PIN        GPIO_PIN_0      /* reed switch to GND, active LOW */
#define ACCEL_VDD_PORT  GPIOA
#define ACCEL_VDD_PIN   GPIO_PIN_3      /* LIS2DW12 supply (kept on, sensor idles in power-down) */

#define FW_VERSION_MAJOR  1
#define FW_VERSION_MINOR  5

extern I2C_HandleTypeDef hi2c1;

void SystemClock_Config(void);
void Error_Handler(void);
