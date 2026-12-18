# AirSensor OTA loader: ST BLE_Ota (STM32CubeWB 1.23, NUCLEO-WB15CC) adapted for the AirSensor tag
# (STM32WB1MMC). Lives at 0x08000000..0x08006FFF; the AirSensor app starts at 0x08007000.
# Build:  make            Flash once:  make flash   (then the app: AirSensor_FW, make flash)

TARGET = AirSensorLoader
BUILD  = build

CUBE    ?= C:/Users/prymv/STM32Cube/Repository/STM32Cube_FW_WB_V1.23.0
TOOLBIN ?= C:/ST/STM32CubeIDE_1.19.0/STM32CubeIDE/plugins/com.st.stm32cube.ide.mcu.externaltools.gnu-tools-for-stm32.13.3.rel1.win32_1.0.0.202411081344/tools/bin
CLI     ?= "C:/Program Files/STMicroelectronics/STM32Cube/STM32CubeProgrammer/bin/STM32_Programmer_CLI.exe"

HAL   = $(CUBE)/Drivers/STM32WBxx_HAL_Driver
CMSIS = $(CUBE)/Drivers/CMSIS
WPAN  = $(CUBE)/Middlewares/ST/STM32_WPAN

CC = $(TOOLBIN)/arm-none-eabi-gcc
CP = $(TOOLBIN)/arm-none-eabi-objcopy
SZ = $(TOOLBIN)/arm-none-eabi-size

CPU    = -mcpu=cortex-m4 -mthumb -mfpu=fpv4-sp-d16 -mfloat-abi=hard
DEFS   = -DSTM32WB15xx -DUSE_HAL_DRIVER -DUSE_STM32WBXX_NUCLEO
CFLAGS = $(CPU) $(DEFS) -Os -g3 -std=gnu11 -ffunction-sections -fdata-sections --specs=nano.specs -MMD -MP -w

INC  = -ICore/Inc -ISTM32_WPAN/App -ISTM32_WPAN/Target
INC += -I$(HAL)/Inc -I$(HAL)/Inc/Legacy -I$(CMSIS)/Device/ST/STM32WBxx/Include -I$(CMSIS)/Include
INC += -I$(CUBE)/Drivers/BSP/NUCLEO-WB15CC
INC += -I$(WPAN) -I$(WPAN)/ble -I$(WPAN)/ble/core -I$(WPAN)/ble/core/auto -I$(WPAN)/ble/core/template
INC += -I$(WPAN)/interface/patterns/ble_thread -I$(WPAN)/interface/patterns/ble_thread/tl
INC += -I$(WPAN)/interface/patterns/ble_thread/shci -I$(WPAN)/utilities
INC += -I$(CUBE)/Utilities/sequencer -I$(CUBE)/Utilities/lpm/tiny_lpm

LDFLAGS  = $(CPU) -Tloader.ld --specs=nosys.specs --specs=nano.specs
LDFLAGS += -Wl,--gc-sections -Wl,--no-warn-rwx-segments -Wl,-Map=$(BUILD)/$(TARGET).map -lc -lm

SRCS = $(wildcard Core/Src/*.c) STM32_WPAN/App/app_ble.c STM32_WPAN/App/otas_app.c STM32_WPAN/Target/hw_ipcc.c \
  $(addprefix $(HAL)/Src/stm32wbxx_, hal.c hal_adc.c hal_adc_ex.c hal_cortex.c hal_dma.c hal_exti.c hal_flash.c \
      hal_flash_ex.c hal_gpio.c hal_pwr.c hal_pwr_ex.c hal_rcc.c hal_rcc_ex.c hal_rtc.c hal_rtc_ex.c \
      hal_uart.c hal_uart_ex.c hal_hsem.c) \
  $(CUBE)/Utilities/lpm/tiny_lpm/stm32_lpm.c $(CUBE)/Utilities/sequencer/stm32_seq.c \
  $(addprefix $(WPAN)/utilities/, dbg_trace.c otp.c stm_list.c stm_queue.c) \
  $(WPAN)/ble/svc/Src/otas_stm.c $(WPAN)/ble/svc/Src/svc_ctl.c \
  $(addprefix $(WPAN)/ble/core/auto/, ble_gap_aci.c ble_gatt_aci.c ble_hal_aci.c ble_hci_le.c ble_l2cap_aci.c) \
  $(WPAN)/ble/core/template/osal.c \
  $(WPAN)/interface/patterns/ble_thread/shci/shci.c \
  $(addprefix $(WPAN)/interface/patterns/ble_thread/tl/, hci_tl.c hci_tl_if.c shci_tl.c shci_tl_if.c tl_mbox.c)

OBJS = $(addprefix $(BUILD)/,$(notdir $(SRCS:.c=.o))) $(BUILD)/startup_stm32wb15ccux.o
vpath %.c $(sort $(dir $(SRCS)))

.PHONY: all clean flash
all: $(BUILD)/$(TARGET).hex
	@$(SZ) $(BUILD)/$(TARGET).elf

$(BUILD)/$(TARGET).hex: $(BUILD)/$(TARGET).elf
	$(CP) -O ihex $< $@

$(BUILD)/$(TARGET).elf: $(OBJS)
	$(CC) $^ $(LDFLAGS) -o $@

$(BUILD)/%.o: %.c | $(BUILD)
	$(CC) $(CFLAGS) $(INC) -c $< -o $@

$(BUILD)/startup_stm32wb15ccux.o: startup_stm32wb15ccux.s | $(BUILD)
	$(CC) $(CPU) -x assembler-with-cpp -c $< -o $@

$(BUILD):
	mkdir -p $@

# erases only the loader pages (0..13): app, data log and settings stay
flash: $(BUILD)/$(TARGET).hex
	$(CLI) -c port=SWD mode=UR -e [0 13] -w $< -v -rst

clean:
	rm -rf $(BUILD)

-include $(wildcard $(BUILD)/*.d)
