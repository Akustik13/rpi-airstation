/* BME280 / BMP280 backend (forced mode, Bosch integer compensation, datasheet BST-BME280-DS002). */
#include "sensor.h"
#include "power.h"
#include "stm32wbxx_hal.h"

static uint8_t s_addr, s_has_hum;
static struct {
    uint16_t T1; int16_t T2, T3;
    uint16_t P1; int16_t P2, P3, P4, P5, P6, P7, P8, P9;
    uint8_t  H1; int16_t H2; uint8_t H3; int16_t H4, H5; int8_t H6;
} c;
static int32_t t_fine;

static uint8_t rd(uint8_t reg, uint8_t *b, uint8_t n) { return sens_i2c_read(reg, b, n, &s_addr) == 0; }
static uint8_t wr(uint8_t reg, uint8_t v)             { return sens_i2c_write(reg, &v, 1U, &s_addr) == 0; }

uint8_t Bme280_Init(uint8_t addr, uint8_t has_hum)
{
    uint8_t b[24];
    s_addr = addr; s_has_hum = has_hum;
    if (!wr(0xE0U, 0xB6U)) return 0U;     /* soft reset */
    HAL_Delay(5U);
    if (!rd(0x88U, b, 24U)) return 0U;
    c.T1 = (uint16_t)(b[0] | b[1] << 8);  c.T2 = (int16_t)(b[2] | b[3] << 8);  c.T3 = (int16_t)(b[4] | b[5] << 8);
    c.P1 = (uint16_t)(b[6] | b[7] << 8);  c.P2 = (int16_t)(b[8] | b[9] << 8);  c.P3 = (int16_t)(b[10] | b[11] << 8);
    c.P4 = (int16_t)(b[12] | b[13] << 8); c.P5 = (int16_t)(b[14] | b[15] << 8); c.P6 = (int16_t)(b[16] | b[17] << 8);
    c.P7 = (int16_t)(b[18] | b[19] << 8); c.P8 = (int16_t)(b[20] | b[21] << 8); c.P9 = (int16_t)(b[22] | b[23] << 8);
    if (has_hum) {
        if (!rd(0xA1U, &c.H1, 1U)) return 0U;
        if (!rd(0xE1U, b, 7U)) return 0U;
        c.H2 = (int16_t)(b[0] | b[1] << 8);
        c.H3 = b[2];
        c.H4 = (int16_t)(((int16_t)(int8_t)b[3] << 4) | (b[4] & 0x0FU));
        c.H5 = (int16_t)(((int16_t)(int8_t)b[5] << 4) | (b[4] >> 4));
        c.H6 = (int8_t)b[6];
    }
    return 1U;
}

static int32_t comp_t(int32_t adc)
{
    int32_t v1 = (((adc >> 3) - ((int32_t)c.T1 << 1)) * c.T2) >> 11;
    int32_t v2 = (((((adc >> 4) - (int32_t)c.T1) * ((adc >> 4) - (int32_t)c.T1)) >> 12) * c.T3) >> 14;
    t_fine = v1 + v2;
    return (t_fine * 5 + 128) >> 8;
}

static uint32_t comp_p(int32_t adc)   /* Pa × 256 */
{
    int64_t v1 = (int64_t)t_fine - 128000, v2, p;
    v2 = v1 * v1 * c.P6;
    v2 += (v1 * c.P5) << 17;
    v2 += ((int64_t)c.P4) << 35;
    v1 = ((v1 * v1 * c.P3) >> 8) + ((v1 * c.P2) << 12);
    v1 = ((((int64_t)1) << 47) + v1) * c.P1 >> 33;
    if (v1 == 0) return 0U;
    p = 1048576 - adc;
    p = (((p << 31) - v2) * 3125) / v1;
    v1 = ((int64_t)c.P9 * (p >> 13) * (p >> 13)) >> 25;
    v2 = ((int64_t)c.P8 * p) >> 19;
    p = ((p + v1 + v2) >> 8) + ((int64_t)c.P7 << 4);
    return (uint32_t)p;
}

static uint32_t comp_h(int32_t adc)   /* %RH × 1024 */
{
    int32_t v = t_fine - 76800;
    v = (((((adc << 14) - ((int32_t)c.H4 << 20) - ((int32_t)c.H5 * v)) + 16384) >> 15) *
         (((((((v * c.H6) >> 10) * (((v * (int32_t)c.H3) >> 11) + 32768)) >> 10) + 2097152) * c.H2 + 8192) >> 14));
    v -= (((((v >> 15) * (v >> 15)) >> 7) * (int32_t)c.H1) >> 4);
    if (v < 0) v = 0;
    if (v > 419430400) v = 419430400;
    return (uint32_t)(v >> 12);
}

uint8_t Bme280_Measure(SensData_t *o)
{
    uint8_t b[8];
    if (s_has_hum && !wr(0xF2U, 0x01U)) return 0U;   /* osrs_h ×1 */
    if (!wr(0xF4U, (0x02U << 5) | (0x03U << 2) | 0x01U)) return 0U;  /* T×2 P×4 forced */
    uint32_t t0 = HAL_GetTick();
    Power_Nap(s_has_hum ? 19U : 16U);       /* T x2, P x4 (H x1): 18.5 / 15.6 ms typ. (datasheet 9.1), asleep */
    for (;;) {
        if (!rd(0xF3U, b, 1U)) return 0U;
        if (!(b[0] & 0x08U) || (HAL_GetTick() - t0) >= 100U) break;
        HAL_Delay(1U);
    }
    if (!rd(0xF7U, b, s_has_hum ? 8U : 6U)) return 0U;

    int32_t adc_p = (int32_t)(((uint32_t)b[0] << 12) | ((uint32_t)b[1] << 4) | (b[2] >> 4));
    int32_t adc_t = (int32_t)(((uint32_t)b[3] << 12) | ((uint32_t)b[4] << 4) | (b[5] >> 4));
    o->temp_c100 = (int16_t)comp_t(adc_t);
    o->press_pa  = comp_p(adc_p) / 256U;
    if (s_has_hum) {
        int32_t adc_h = (int32_t)(((uint32_t)b[6] << 8) | b[7]);
        o->hum_c100 = (uint16_t)((comp_h(adc_h) * 100U) / 1024U);
        o->has_hum  = 1U;
    }
    return 1U;
}
