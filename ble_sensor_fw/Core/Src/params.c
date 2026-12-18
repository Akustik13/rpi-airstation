#include "params.h"
#include <string.h>

static const ParamDef_t k_params[] = {
    { 0x01, 1, CAP_BATTERY,     "battery",     "%"     },
    { 0x02, 2, CAP_TEMPERATURE, "temperature", "C"     },
    { 0x03, 2, CAP_HUMIDITY,    "humidity",    "%"     },
    { 0x04, 3, CAP_PRESSURE,    "pressure",    "hPa"   },
    { 0x05, 3, CAP_ILLUMINANCE, "illuminance", "lx"    },
    { 0x08, 2, CAP_DEWPOINT,    "dewpoint",    "C"     },
    { 0x0C, 2, CAP_VOLTAGE,     "voltage",     "V"     },
    { 0x15, 1, CAP_BATT_LOW,    "battery_low", ""      },
    { 0x0D, 2, CAP_PM25,        "pm2_5",       "ug/m3" },
    { 0x0E, 2, CAP_PM10,        "pm10",        "ug/m3" },
    { 0x12, 2, CAP_CO2,         "co2",         "ppm"   },
    { 0x13, 2, CAP_TVOC,        "tvoc",        "ug/m3" },
};

uint8_t Param_Count(void) { return (uint8_t)(sizeof(k_params) / sizeof(k_params[0])); }
const ParamDef_t *Param_At(uint8_t i) { return (i < Param_Count()) ? &k_params[i] : 0; }

const ParamDef_t *Param_Find(uint8_t id)
{
    for (uint8_t i = 0U; i < Param_Count(); i++)
        if (k_params[i].id == id) return &k_params[i];
    return 0;
}

void Meas_Clear(MeasList_t *m) { memset(m, 0, sizeof(*m)); }

void Meas_Add(MeasList_t *m, uint8_t id, int32_t raw)
{
    if (m->n >= MEAS_MAX || !Param_Find(id)) return;
    uint8_t i = m->n;
    while (i > 0U && m->v[i - 1U].id > id) { m->v[i] = m->v[i - 1U]; i--; }   /* BTHome: ascending ids */
    m->v[i].id = id; m->v[i].raw = raw;
    m->n++;
}

uint16_t Meas_Caps(const MeasList_t *m)
{
    uint16_t c = m->gas_ohm ? CAP_GAS_RES : 0U;
    for (uint8_t i = 0U; i < m->n; i++) c |= Param_Find(m->v[i].id)->cap;
    return c;
}

uint8_t Meas_Serialize(const MeasList_t *m, uint8_t *idx, uint8_t *out, uint8_t max)
{
    uint8_t w = 0U;
    while (*idx < m->n) {
        const ParamDef_t *p = Param_Find(m->v[*idx].id);
        if ((uint8_t)(w + 1U + p->len) > max) break;
        out[w++] = p->id;
        uint32_t r = (uint32_t)m->v[*idx].raw;
        for (uint8_t b = 0U; b < p->len; b++) out[w++] = (uint8_t)(r >> (8U * b));
        (*idx)++;
    }
    return w;
}
