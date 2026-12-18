#pragma once
#include <stdint.h>
/* Supply voltage from internal VREFINT (no divider). Returns mV, 0 on error. */
uint16_t Vbat_ReadMv(void);
