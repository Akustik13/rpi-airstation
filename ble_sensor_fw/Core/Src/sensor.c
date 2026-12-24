/* Bosch environmental sensor auto-detection on I2C1 (PB6/PB7).
 *
 *  reg 0xD0 (chip id)   reg 0xF0 (variant)   part      driver
 *  0x61                 0x00                 BME680    Bosch BME68x SensorAPI
 *  0x61                 0x01                 BME688    Bosch BME68x SensorAPI
 *  0x61                 0x02                 BME690    Bosch BME69x SensorAPI (new T/P compensation)
 *  0x60                 -                    BME280    sens_bme280.c
 *  0x58                 -                    BMP280    sens_bme280.c (no humidity)
 *
 *  reg 0x00 (chip id), same addresses 0x76 / 0x77:
 *  0x50                                      BMP388    sens_bmp3.c (temperature + pressure)
 *  0x60                                      BMP390    sens_bmp3.c
 *
 *  reg 0x01 (chip id), addresses 0x46 / 0x47:
 *  0x50                                      BMP581    sens_bmp5.c (temperature + pressure)
 *  0x51                                      BMP585    sens_bmp5.c
 */
#include "sensor.h"
#include "power.h"
#include "main.h"

uint8_t g_sens_type    = SENS_NONE;
uint8_t g_sens_addr    = 0U;
uint8_t g_sens_chip_id = 0U;
uint8_t g_sens_variant = 0U;

int8_t sens_i2c_read(uint8_t reg, uint8_t *data, uint32_t len, void *intf)
{
    uint8_t a = *(uint8_t *)intf;
    return (HAL_I2C_Mem_Read(&hi2c1, (uint16_t)(a << 1), reg, I2C_MEMADD_SIZE_8BIT,
                             data, (uint16_t)len, 50U) == HAL_OK) ? 0 : -1;
}

int8_t sens_i2c_write(uint8_t reg, const uint8_t *data, uint32_t len, void *intf)
{
    uint8_t a = *(uint8_t *)intf;
    return (HAL_I2C_Mem_Write(&hi2c1, (uint16_t)(a << 1), reg, I2C_MEMADD_SIZE_8BIT,
                              (uint8_t *)data, (uint16_t)len, 50U) == HAL_OK) ? 0 : -1;
}

void sens_delay_us(uint32_t us, void *intf)
{
    (void)intf;
    Power_Nap((us + 999U) / 1000U);     /* BME68x: T/P/H + 100 ms heater; the CPU sleeps meanwhile */
}

static uint8_t _read8(uint8_t addr, uint8_t reg, uint8_t *v)
{
    return (HAL_I2C_Mem_Read(&hi2c1, (uint16_t)(addr << 1), reg, I2C_MEMADD_SIZE_8BIT,
                             v, 1U, 20U) == HAL_OK) ? 1U : 0U;
}

uint8_t Sensor_Detect(void)
{
    static const uint8_t addrs[4] = { 0x76U, 0x77U, 0x46U, 0x47U };

    g_sens_type = SENS_NONE;
    g_sens_addr = 0U; g_sens_chip_id = 0U;   /* info shows what answered (diagnosis) */
    for (uint8_t i = 0U; i < 4U; i++) {
        uint8_t a = addrs[i], id = 0U;
        if (a < 0x76U) {                               /* BMP581 / BMP585 */
            if (!_read8(a, 0x01U, &id)) continue;
            g_sens_addr = a; g_sens_chip_id = id; g_sens_variant = 0U;
            if ((id == 0x50U || id == 0x51U) && Bmp5_Init(a))
                g_sens_type = (id == 0x51U) ? SENS_BMP585 : SENS_BMP581;
            if (g_sens_type != SENS_NONE) return 1U;
            continue;
        }
        if (!_read8(a, 0xD0U, &id)) continue;
        g_sens_addr    = a;
        g_sens_chip_id = id;

        if (id == 0x61U) {
            uint8_t var = 0xFFU;
            (void)_read8(a, 0xF0U, &var);
            g_sens_variant = var;
            if (var == 0x02U) {
                if (Bme69x_Init(a)) g_sens_type = SENS_BME690;
            } else {
                if (Bme68x_Init(a)) g_sens_type = (var == 0x01U) ? SENS_BME688 : SENS_BME680;
            }
        } else if (id == 0x60U) {
            if (Bme280_Init(a, 1U)) g_sens_type = SENS_BME280;
        } else if (id == 0x58U || id == 0x57U || id == 0x56U) {   /* BMP280 (0x56/0x57: early silicon) */
            if (Bme280_Init(a, 0U)) g_sens_type = SENS_BMP280;
        } else if (_read8(a, 0x00U, &id) && (id == 0x50U || id == 0x60U)) {   /* BMP388 / BMP390 */
            g_sens_chip_id = id;
            if (Bmp3_Init(a)) g_sens_type = (id == 0x60U) ? SENS_BMP390 : SENS_BMP388;
        }
        if (g_sens_type != SENS_NONE) return 1U;
    }
    {   /* AHT10 / AHT20: 0x38, no register map: a plain read gives the status byte */
        uint8_t st = 0U;
        if (Aht_Init(&st)) {
            g_sens_addr = 0x38U; g_sens_chip_id = st; g_sens_variant = 0U;
            g_sens_type = SENS_AHT10;
            return 1U;
        }
    }
    return 0U;
}

uint8_t Sensor_Measure(SensData_t *out, uint8_t gas_en, uint16_t heater_c)
{
    SensData_t d = {0};
    uint8_t ok = 0U;

    switch (g_sens_type) {
    case SENS_BME680:
    case SENS_BME688: ok = Bme68x_Measure(&d, gas_en, heater_c); break;
    case SENS_BME690: ok = Bme69x_Measure(&d, gas_en, heater_c); break;
    case SENS_BME280:
    case SENS_BMP280: ok = Bme280_Measure(&d); break;
    case SENS_BMP388:
    case SENS_BMP390: ok = Bmp3_Measure(&d); break;
    case SENS_BMP581:
    case SENS_BMP585: ok = Bmp5_Measure(&d); break;
    case SENS_AHT10:  ok = Aht_Measure(&d); break;
    default: break;
    }
    d.valid = ok;
    *out = d;
    return ok;
}

const char *Sensor_Name(void)
{
    switch (g_sens_type) {
    case SENS_BME680: return "BME680";
    case SENS_BME688: return "BME688";
    case SENS_BME690: return "BME690";
    case SENS_BME280: return "BME280";
    case SENS_BMP280: return "BMP280";
    case SENS_BMP388: return "BMP388";
    case SENS_BMP390: return "BMP390";
    case SENS_BMP581: return "BMP581";
    case SENS_BMP585: return "BMP585";
    case SENS_AHT10:  return "AHT10";
    default:          return "none";
    }
}
