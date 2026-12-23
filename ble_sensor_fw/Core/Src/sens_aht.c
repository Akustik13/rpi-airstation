/* AHT10 (also AHT20/AHT21): temperature + humidity, I2C 0x38.
 * No sleep command is needed: after each measurement the sensor idles by itself
 * (~0.25 uA per the Aosong datasheet), so it is measured on demand like the Bosch ones. */
#include "main.h"
#include "sensor.h"
#include "power.h"

#define AHT_ADDR  (0x38U << 1)

static uint8_t _tx(const uint8_t *d, uint16_t n)
{
    return HAL_I2C_Master_Transmit(&hi2c1, AHT_ADDR, (uint8_t *)d, n, 20U) == HAL_OK;
}

static uint8_t _rx(uint8_t *d, uint16_t n)
{
    return HAL_I2C_Master_Receive(&hi2c1, AHT_ADDR, d, n, 20U) == HAL_OK;
}

/* 1: an AHT answered and is calibrated. *status gets its status byte (diagnosis). */
uint8_t Aht_Init(uint8_t *status)
{
    static const uint8_t init10[3] = { 0xE1U, 0x08U, 0x00U };   /* AHT10 */
    static const uint8_t init20[3] = { 0xBEU, 0x08U, 0x00U };   /* AHT20 / AHT21 */
    uint8_t s = 0U;
    HAL_Delay(40U);                                  /* power-up time */
    if (!_rx(&s, 1U)) return 0U;
    if (!(s & 0x08U)) {                              /* not calibrated yet: load the factory calibration */
        if (!_tx(init10, 3U)) (void)_tx(init20, 3U);
        HAL_Delay(10U);
        if (!_rx(&s, 1U)) return 0U;
    }
    *status = s;
    return (s & 0x08U) ? 1U : 0U;
}

uint8_t Aht_Measure(SensData_t *o)
{
    static const uint8_t trig[3] = { 0xACU, 0x33U, 0x00U };
    uint8_t b[6];
    if (!_tx(trig, 3U)) return 0U;
    Power_Nap(80U);                                  /* > 75 ms, asleep */
    for (uint8_t i = 0U; ; i++) {
        if (!_rx(b, 6U)) return 0U;
        if (!(b[0] & 0x80U)) break;                  /* not busy */
        if (i >= 5U) return 0U;
        Power_Nap(10U);
    }
    uint32_t rh = ((uint32_t)b[1] << 12) | ((uint32_t)b[2] << 4) | (b[3] >> 4);
    uint32_t t  = (((uint32_t)b[3] & 0x0FU) << 16) | ((uint32_t)b[4] << 8) | b[5];
    o->hum_c100  = (uint16_t)((rh * 10000ULL) >> 20);
    o->temp_c100 = (int16_t)(((int32_t)((t * 20000ULL) >> 20)) - 5000);
    o->has_hum   = 1U;
    o->no_press  = 1U;
    return 1U;
}
