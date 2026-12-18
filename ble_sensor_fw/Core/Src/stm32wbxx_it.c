#include "main.h"
#include "hw.h"

void NMI_Handler(void)          { NVIC_SystemReset(); }
void HardFault_Handler(void)    { Error_Handler(); }
void MemManage_Handler(void)    { Error_Handler(); }
void BusFault_Handler(void)     { Error_Handler(); }
void UsageFault_Handler(void)   { Error_Handler(); }
void SVC_Handler(void)          {}
void DebugMon_Handler(void)     {}
void PendSV_Handler(void)       {}
void SysTick_Handler(void)      { HAL_IncTick(); }
void IPCC_C1_RX_IRQHandler(void){ HW_IPCC_Rx_Handler(); }
void IPCC_C1_TX_IRQHandler(void){ HW_IPCC_Tx_Handler(); }
void HSEM_IRQHandler(void)      { HAL_HSEM_IRQHandler(); }
void EXTI0_IRQHandler(void)     { HAL_GPIO_EXTI_IRQHandler(GPIO_PIN_0); }
