#pragma once
#include <stdint.h>

typedef enum {
    SENS_NONE   = 0,
    SENS_BME680 = 1,
    SENS_BME688 = 2,
    SENS_BME690 = 3,
    SENS_BME280 = 4,
    SENS_BMP280 = 5,
    SENS_BMP388 = 6,
    SENS_BMP390 = 7,
    SENS_BMP581 = 8,
    SENS_BMP585 = 9,
    SENS_AHT10  = 10,   /* also AHT20 / AHT21 */
} SensType_t;

typedef struct {
    uint8_t  valid;
    uint8_t  has_hum;
    uint8_t  gas_valid;
    uint8_t  no_press;    /* 1: the sensor has no barometer (AHT10) */
    int16_t  temp_c100;   /* °C × 100 */
    uint16_t hum_c100;    /* %RH × 100 */
    uint32_t press_pa;    /* Pa */
    uint32_t gas_ohm;     /* Ohm, 0 if not measured */
} SensData_t;

extern uint8_t g_sens_type;
extern uint8_t g_sens_addr;
extern uint8_t g_sens_chip_id;
extern uint8_t g_sens_variant;

uint8_t     Sensor_Detect(void);
uint8_t     Sensor_Measure(SensData_t *out, uint8_t gas_en, uint16_t heater_c);
const char *Sensor_Name(void);

/* shared Bosch-API I2C glue (sensor.c) */
int8_t sens_i2c_read(uint8_t reg, uint8_t *data, uint32_t len, void *intf);
int8_t sens_i2c_write(uint8_t reg, const uint8_t *data, uint32_t len, void *intf);
void   sens_delay_us(uint32_t us, void *intf);

/* per-family backends */
uint8_t Bme68x_Init(uint8_t addr);
uint8_t Bme68x_Measure(SensData_t *o, uint8_t gas_en, uint16_t heater_c);
uint8_t Bme69x_Init(uint8_t addr);
uint8_t Bme69x_Measure(SensData_t *o, uint8_t gas_en, uint16_t heater_c);
uint8_t Bme280_Init(uint8_t addr, uint8_t has_hum);
uint8_t Bme280_Measure(SensData_t *o);
uint8_t Bmp3_Init(uint8_t addr);
uint8_t Bmp3_Measure(SensData_t *o);
uint8_t Bmp5_Init(uint8_t addr);
uint8_t Bmp5_Measure(SensData_t *o);
uint8_t Aht_Init(uint8_t *status);
uint8_t Aht_Measure(SensData_t *o);
