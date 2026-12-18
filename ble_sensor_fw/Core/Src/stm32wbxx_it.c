#include "main.h"
#include "hw.h"
#include "health.h"

void NMI_Handler(void)          { NVIC_SystemReset(); }
/* HardFault: keep the faulting PC for the next boot's reset event, then reset */
void HardFault_C(const uint32_t *sp) { Health_FaultPc(sp[6]); Error_Handler(); }
__attribute__((naked)) void HardFault_Handler(void)
{
    __asm volatile("tst lr, #4\n ite eq\n mrseq r0, msp\n mrsne r0, psp\n b HardFault_C\n");
}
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
