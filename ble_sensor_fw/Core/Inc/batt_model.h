#pragma once
/* Current model of the tag (fw 2.4), measured with a PPK2 at 3.6 V on a tag with a BME688
 * (STM32WB1MMC, LDO mode, factory settings unless noted). Change the numbers here only.
 * Charge used = Stop1 time x I_STOP + awake time x I_RUN (I_CONN while a phone / station is connected)
 *             + advertising events x Q_ADV(tx power) + gas heater time x I_HEATER(heater temperature)
 *             + LED on time x I_LED.
 * Self-discharge of the battery is not counted as used: it only shortens the days left (batt.c). */
#define BM_I_STOP_NA     7000U    /* asleep: Stop1 + RTC + radio core 5.9 uA, radio calibration about every 32 s 1.1 uA */
#define BM_I_RUN_UA      4400U    /* CPU1 awake: measurement, waiting for the sensor (HAL_Delay), publishing, uA */
#define BM_I_CONN_UA     2500U    /* connected: connection events + Sleep (WFI) between them, uA (6 s config session = 15 mC) */
#define BM_I_LED_UA      5400U    /* LED on at 3.6 V, uA (the CPU sleeps meanwhile) */
#define BM_LED_VF_MV     2650U    /* LED current falls with the supply: (mV - 2650) x 5.7 uA, */
#define BM_LED_UA_10MV   57U      /* 2.0 mA at 3.0 V, none at 2.4 V (measured) */

/* One advertising event on 3 channels, nC (= uA x ms), at the tx_power codes the app offers; codes
 * in between are interpolated. Measured without a scan response: +6 dBm 28.8 uC, 0 dBm 24.4, -5 18.8,
 * -20 17.1; a scan response to an active scanner (the station scans actively all the time) adds
 * 4..7 uC, counted here for every event. Independent of the supply voltage (2.4..3.6 V). */
#define BM_ADV_N         9U
#define BM_ADV_CODES     { 0x00U, 0x01U, 0x06U, 0x0AU, 0x0FU, 0x19U, 0x1BU, 0x1DU, 0x1FU }
#define BM_ADV_NC        { 21000U, 21100U, 21500U, 22200U, 23600U, 29400U, 32600U, 34400U, 36100U }

/* BME68x / BME69x gas heater on top of the awake CPU, uA, by heater temperature (100 ms per measurement) */
#define BM_HEAT_N        3U
#define BM_HEAT_C        { 200U, 300U, 400U }
#define BM_HEAT_UA       { 9300U, 11000U, 12100U }

/* Battery self-discharge, 0.1 %/year of the capacity: lithium cells about 1 %, alkaline about 2 % */
#define BM_SELF_LI_PM    10U
#define BM_SELF_ALK_PM   20U
