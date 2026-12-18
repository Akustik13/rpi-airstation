#pragma once
#include <stdint.h>

/* Measurement parameters. Every value the sensor sends is a BTHome v2 object
 * (id defines name, size, scale and unit — https://bthome.io/format/), so the
 * station parses new parameters without firmware-specific code.
 * To add a parameter: add a row to k_params[] in params.c and call Meas_Add()
 * with its BTHome id from the sensor backend. */

/* capability bits, advertised in the "AS" descriptor (scan response) */
#define CAP_BATTERY      (1U << 0)
#define CAP_TEMPERATURE  (1U << 1)
#define CAP_HUMIDITY     (1U << 2)
#define CAP_PRESSURE     (1U << 3)
#define CAP_VOLTAGE      (1U << 4)
#define CAP_GAS_RES      (1U << 5)   /* not a BTHome object: in the descriptor */
#define CAP_TVOC         (1U << 6)
#define CAP_CO2          (1U << 7)
#define CAP_ILLUMINANCE  (1U << 8)
#define CAP_PM25         (1U << 9)
#define CAP_PM10         (1U << 10)
#define CAP_DEWPOINT     (1U << 11)
#define CAP_BATT_LOW     (1U << 12)   /* BTHome binary 0x15 */

typedef struct {
    uint8_t     id;       /* BTHome object id */
    uint8_t     len;      /* bytes */
    uint16_t    cap;      /* CAP_* bit */
    const char *key;      /* name for the GATT info descriptor */
    const char *unit;
} ParamDef_t;

#define MEAS_MAX  12

typedef struct {
    uint8_t n;
    struct { uint8_t id; int32_t raw; } v[MEAS_MAX];   /* sorted by id */
    uint32_t gas_ohm;     /* 0 = none */
} MeasList_t;

const ParamDef_t *Param_Find(uint8_t id);
uint8_t  Param_Count(void);
const ParamDef_t *Param_At(uint8_t i);

void     Meas_Clear(MeasList_t *m);
void     Meas_Add(MeasList_t *m, uint8_t id, int32_t raw);
uint16_t Meas_Caps(const MeasList_t *m);
/* Serialize objects starting at *idx into out (max bytes); advances *idx. Returns bytes written. */
uint8_t  Meas_Serialize(const MeasList_t *m, uint8_t *idx, uint8_t *out, uint8_t max);
