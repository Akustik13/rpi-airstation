#pragma once
/* Current model of the tag (fw 2.2). ESTIMATES until measured with a PPK2: change them here only.
 * Charge used = Stop1 time x I_STOP + awake time x I_RUN (I_WFI while a phone / station is connected)
 *             + advertising events x Q_ADV + gas heater time x I_HEATER + LED on time x I_LED. */
#define BM_I_STOP_NA     6000U    /* Stop1 + RTC + LSE + CPU2 idle + sensor asleep, nA */
#define BM_I_RUN_UA      3500U    /* CPU1 running at 32 MHz (measurement, HAL_Delay), uA */
#define BM_I_WFI_UA      1500U    /* connected: Sleep (WFI) between connection events, uA */
#define BM_Q_ADV0_NC    15000U    /* one advertising event on 3 channels at <= 0 dBm, nC (= uA x ms) */
#define BM_Q_ADV6_NC    25000U    /* same at +6 dBm (tx_power >= 0x1C) */
#define BM_I_HEATER_UA  12000U    /* BME68x/69x gas heater on, uA */
#define BM_I_LED_UA      2000U    /* LED on, uA */
