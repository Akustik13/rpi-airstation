/* BMP581 / BMP585 backend (forced mode). The chip compensates itself:
 * temperature = signed 24 bit / 2^16 °C, pressure = 24 bit / 2^6 Pa. */
#include "sensor.h"
#include "stm32wbxx_hal.h"

#define R_CHIP_ID   0x01U   /* 0x50 BMP581, 0x51 BMP585 */
#define R_INT_SRC   0x15U   /* bit0: data-ready flag in INT_STATUS */
#define R_DATA      0x1DU   /* 0x1D..0x1F temperature, 0x20..0x22 pressure, XLSB first */
#define R_INT_STAT  0x27U   /* bit0 data ready, bit4 power-on / soft reset done (clears on read) */
#define R_STATUS    0x28U   /* bit1 NVM ready, bit2 NVM error */
#define R_DSP_IIR   0x31U
#define R_OSR       0x36U   /* [2:0] osr_t, [5:3] osr_p, bit6 press_en */
#define R_ODR       0x37U   /* [1:0] pwr_mode: 0 standby, 2 forced; [6:2] odr; bit7 deep_dis */
#define R_CMD       0x7EU

static uint8_t s_addr;

static uint8_t rd(uint8_t reg, uint8_t *b, uint8_t n) { return sens_i2c_read(reg, b, n, &s_addr) == 0; }
static uint8_t wr(uint8_t reg, uint8_t v)             { return sens_i2c_write(reg, &v, 1U, &s_addr) == 0; }

uint8_t Bmp5_Init(uint8_t addr)
{
    uint8_t v = 0U;
    s_addr = addr;
    (void)wr(R_CMD, 0xB6U);                           /* soft reset */
    HAL_Delay(3U);
    if (!rd(R_CHIP_ID, &v, 1U) || (v != 0x50U && v != 0x51U)) return 0U;
    for (uint8_t i = 0U; i < 10U; i++) {              /* NVM loaded, no error */
        if (!rd(R_STATUS, &v, 1U)) return 0U;
        if (v & 0x04U) return 0U;
        if (v & 0x02U) break;
        HAL_Delay(1U);
    }
    (void)rd(R_INT_STAT, &v, 1U);                     /* clears the reset flag */
    return wr(R_INT_SRC, 0x01U) && wr(R_DSP_IIR, 0x00U) &&
           wr(R_OSR, 0x40U | (3U << 3) | 0U) &&       /* pressure on, P ×8, T ×1 */
           wr(R_ODR, 0x80U);                          /* standby, deep standby off */
}

uint8_t Bmp5_Measure(SensData_t *o)
{
    uint8_t b[6], v = 0U, m = 0U, ok = 0U;
    (void)rd(R_INT_STAT, &v, 1U);                     /* drop a stale flag */
    if (!wr(R_ODR, 0x80U | 0x02U)) return 0U;         /* forced: one measurement, then standby */
    for (uint8_t i = 0U; i < 40U && !ok; i++) {
        HAL_Delay(2U);
        if (rd(R_INT_STAT, &v, 1U) && (v & 0x01U)) ok = 1U;
        else if (i >= 4U && rd(R_ODR, &m, 1U) && (m & 0x03U) == 0U) ok = 1U;   /* back in standby */
    }
    if (!ok || !rd(R_DATA, b, 6U)) return 0U;
    int32_t  t = (int32_t)((uint32_t)b[0] << 8 | (uint32_t)b[1] << 16 | (uint32_t)b[2] << 24) >> 8;
    uint32_t p = (uint32_t)b[3] | (uint32_t)b[4] << 8 | (uint32_t)b[5] << 16;
    if (p == 0U) return 0U;
    o->temp_c100 = (int16_t)((t * 100 + (t >= 0 ? 32768 : -32768)) / 65536);
    o->press_pa  = (p + 32U) >> 6;
    return 1U;
}
