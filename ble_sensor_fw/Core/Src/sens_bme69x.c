/* BME69x family backend (Bosch BME69x SensorAPI, forced mode, FPU build). */
#include "sensor.h"
#include "power.h"
#include "stm32wbxx_hal.h"
#include "bme69x.h"

static struct bme69x_dev s_dev;
static uint8_t s_addr;

uint8_t Bme69x_Init(uint8_t addr)
{
    s_addr          = addr;
    s_dev.intf      = BME69X_I2C_INTF;
    s_dev.intf_ptr  = &s_addr;
    s_dev.read      = sens_i2c_read;
    s_dev.write     = sens_i2c_write;
    s_dev.delay_us  = sens_delay_us;
    s_dev.amb_temp  = 20;
    return (bme69x_init(&s_dev) == BME69X_OK) ? 1U : 0U;
}

uint8_t Bme69x_Measure(SensData_t *o, uint8_t gas_en, uint16_t heater_c)
{
    struct bme69x_conf conf = {0};
    conf.filter  = BME69X_FILTER_OFF;
    conf.odr     = BME69X_ODR_NONE;
    conf.os_hum  = BME69X_OS_1X;
    conf.os_pres = BME69X_OS_4X;
    conf.os_temp = BME69X_OS_2X;
    if (bme69x_set_conf(&conf, &s_dev) < 0) return 0U;

    struct bme69x_heatr_conf h = {0};
    h.enable     = gas_en ? BME69X_ENABLE : BME69X_DISABLE;
    h.heatr_temp = heater_c;
    h.heatr_dur  = 100U;   /* ms */
    if (bme69x_set_heatr_conf(BME69X_FORCED_MODE, &h, &s_dev) < 0) return 0U;

    if (bme69x_set_op_mode(BME69X_FORCED_MODE, &s_dev) < 0) return 0U;

    uint32_t wait_us = bme69x_get_meas_dur(BME69X_FORCED_MODE, &conf, &s_dev);
    if (gas_en) wait_us += (uint32_t)h.heatr_dur * 1000U;
    s_dev.delay_us(wait_us, s_dev.intf_ptr);

    struct bme69x_data data;
    uint8_t n = 0U;
    int8_t r = bme69x_get_data(BME69X_FORCED_MODE, &data, &n, &s_dev);
    if (r < 0 || n == 0U) {
        Power_Nap(20U);    /* conversion may finish a bit later than computed */
        r = bme69x_get_data(BME69X_FORCED_MODE, &data, &n, &s_dev);
        if (r < 0 || n == 0U) return 0U;
    }

    o->temp_c100 = (int16_t)(data.temperature * 100.0f);
    o->press_pa  = (uint32_t)(data.pressure);
    float hum = data.humidity;
    if (hum < 0.0f) hum = 0.0f;
    if (hum > 100.0f) hum = 100.0f;
    o->hum_c100  = (uint16_t)(hum * 100.0f);
    o->has_hum   = 1U;
    if (gas_en && (data.status & BME69X_GASM_VALID_MSK) && (data.status & BME69X_HEAT_STAB_MSK)) {
        o->gas_ohm   = (uint32_t)data.gas_resistance;
        o->gas_valid = 1U;
    }
    s_dev.amb_temp = (int8_t)data.temperature;   /* better heater target next time */
    return 1U;
}
