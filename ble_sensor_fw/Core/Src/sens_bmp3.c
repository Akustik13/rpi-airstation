/* BMP388 / BMP390 backend (forced mode, Bosch floating-point compensation as in the datasheet
 * and the BMP3 SensorAPI). Registers: chip id 0x00, status 0x03, data 0x04.., PWR_CTRL 0x1B,
 * OSR 0x1C, CONFIG (IIR) 0x1F, trimming 0x31..0x45, CMD 0x7E. */
#include "sensor.h"
#include "stm32wbxx_hal.h"

static uint8_t s_addr;
static double  T1, T2, T3, P1, P2, P3, P4, P5, P6, P7, P8, P9, P10, P11;

static uint8_t rd(uint8_t reg, uint8_t *b, uint8_t n) { return sens_i2c_read(reg, b, n, &s_addr) == 0; }
static uint8_t wr(uint8_t reg, uint8_t v)             { return sens_i2c_write(reg, &v, 1U, &s_addr) == 0; }

#define U16(i) ((double)(uint16_t)(b[i] | b[(i) + 1] << 8))
#define S16(i) ((double)(int16_t)(b[i] | b[(i) + 1] << 8))
#define S8(i)  ((double)(int8_t)b[i])

uint8_t Bmp3_Init(uint8_t addr)
{
    uint8_t b[21], st = 0U;
    s_addr = addr;
    if (!wr(0x7EU, 0xB6U)) return 0U;                 /* soft reset */
    for (uint8_t i = 0U; i < 10U && !(st & 0x10U); i++) {   /* STATUS.cmd_rdy */
        HAL_Delay(2U);
        (void)rd(0x03U, &st, 1U);
    }
    if (!rd(0x31U, b, 21U)) return 0U;
    T1  = U16(0) * 256.0;                              /* / 2^-8  */
    T2  = U16(2) / 1073741824.0;                       /* / 2^30  */
    T3  = S8(4) / 281474976710656.0;                   /* / 2^48  */
    P1  = (S16(5) - 16384.0) / 1048576.0;              /* / 2^20  */
    P2  = (S16(7) - 16384.0) / 536870912.0;            /* / 2^29  */
    P3  = S8(9) / 4294967296.0;                        /* / 2^32  */
    P4  = S8(10) / 137438953472.0;                     /* / 2^37  */
    P5  = U16(11) * 8.0;                               /* / 2^-3  */
    P6  = U16(13) / 64.0;                              /* / 2^6   */
    P7  = S8(15) / 256.0;                              /* / 2^8   */
    P8  = S8(16) / 32768.0;                            /* / 2^15  */
    P9  = S16(17) / 281474976710656.0;                 /* / 2^48  */
    P10 = S8(19) / 281474976710656.0;                  /* / 2^48  */
    P11 = S8(20) / 36893488147419103232.0;             /* / 2^65  */
    if (T1 == 0.0 || T2 == 0.0) return 0U;             /* empty trimming: not a BMP3 */
    /* pressure ×8, temperature ×1, IIR off */
    return wr(0x1CU, 0x03U) && wr(0x1FU, 0x00U);
}

uint8_t Bmp3_Measure(SensData_t *o)
{
    uint8_t b[6], st = 0U;
    if (!wr(0x1BU, 0x13U)) return 0U;                 /* pressure + temperature on, forced */
    for (uint8_t i = 0U; i < 40U && (st & 0x60U) != 0x60U; i++) {   /* ~19 ms */
        HAL_Delay(2U);
        if (!rd(0x03U, &st, 1U)) st = 0U;
    }
    if ((st & 0x60U) != 0x60U || !rd(0x04U, b, 6U)) return 0U;

    double up = (double)((uint32_t)b[0] | (uint32_t)b[1] << 8 | (uint32_t)b[2] << 16);
    double ut = (double)((uint32_t)b[3] | (uint32_t)b[4] << 8 | (uint32_t)b[5] << 16);
    double d  = ut - T1;
    double t  = d * T2 + d * d * T3;                   /* °C */
    double t2 = t * t, t3 = t2 * t;
    double p  = (P5 + P6 * t + P7 * t2 + P8 * t3)
              + up * (P1 + P2 * t + P3 * t2 + P4 * t3)
              + up * up * (P9 + P10 * t)
              + up * up * up * P11;                    /* Pa */
    if (t < -45.0 || t > 90.0 || p < 25000.0 || p > 130000.0) return 0U;
    o->temp_c100 = (int16_t)(t * 100.0 + (t >= 0.0 ? 0.5 : -0.5));
    o->press_pa  = (uint32_t)(p + 0.5);
    return 1U;
}
