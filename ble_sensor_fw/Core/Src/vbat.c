/* VDD measurement via internal VREFINT (factory calibrated at 3.0 V, VREFINT_CAL). */
#include "vbat.h"
#include "main.h"

uint16_t Vbat_ReadMv(void)
{
    ADC_HandleTypeDef h = {0};
    h.Instance                   = ADC1;
    h.Init.ClockPrescaler        = ADC_CLOCK_SYNC_PCLK_DIV4;
    h.Init.Resolution            = ADC_RESOLUTION_12B;
    h.Init.DataAlign             = ADC_DATAALIGN_RIGHT;
    h.Init.ScanConvMode          = ADC_SCAN_DISABLE;
    h.Init.EOCSelection          = ADC_EOC_SINGLE_CONV;
    h.Init.LowPowerAutoWait      = DISABLE;
    h.Init.ContinuousConvMode    = DISABLE;
    h.Init.NbrOfConversion       = 1;
    h.Init.DiscontinuousConvMode = DISABLE;
    h.Init.ExternalTrigConv      = ADC_SOFTWARE_START;
    h.Init.ExternalTrigConvEdge  = ADC_EXTERNALTRIGCONVEDGE_NONE;
    h.Init.DMAContinuousRequests = DISABLE;
    h.Init.Overrun               = ADC_OVR_DATA_OVERWRITTEN;
    h.Init.SamplingTimeCommon1   = ADC_SAMPLETIME_160CYCLES_5;

    __HAL_RCC_ADC_CLK_ENABLE();
    if (HAL_ADC_Init(&h) != HAL_OK) return 0U;
    if (HAL_ADCEx_Calibration_Start(&h, ADC_SINGLE_ENDED) != HAL_OK) { HAL_ADC_DeInit(&h); return 0U; }

    ADC_ChannelConfTypeDef ch = {0};
    ch.Channel      = ADC_CHANNEL_VREFINT;
    ch.Rank         = ADC_REGULAR_RANK_1;
    ch.SamplingTime = ADC_SAMPLINGTIME_COMMON_1;
    if (HAL_ADC_ConfigChannel(&h, &ch) != HAL_OK) { HAL_ADC_DeInit(&h); return 0U; }

    uint32_t sum = 0U;
    for (uint8_t i = 0U; i < 8U; i++) {
        if (HAL_ADC_Start(&h) != HAL_OK || HAL_ADC_PollForConversion(&h, 10U) != HAL_OK) {
            HAL_ADC_Stop(&h); HAL_ADC_DeInit(&h); return 0U;
        }
        sum += HAL_ADC_GetValue(&h);
        HAL_ADC_Stop(&h);
    }
    HAL_ADC_DeInit(&h);

    uint32_t raw = sum / 8U;
    if (raw == 0U) return 0U;
    return (uint16_t)(((uint32_t)VREFINT_CAL_VREF * (uint32_t)(*VREFINT_CAL_ADDR)) / raw);
}
