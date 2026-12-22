# AirSensor firmware — STM32WB1MMC (Cortex-M4 CPU1) + BLE full stack on CPU2
# Build:  make            (needs STM32CubeIDE GCC + STM32Cube_FW_WB_V1.23.0, paths below)
# Flash:  make flash      (STM32CubeProgrammer CLI over ST-Link SWD)

TARGET = AirSensor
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

CPU   = -mcpu=cortex-m4 -mthumb -mfpu=fpv4-sp-d16 -mfloat-abi=hard
DEFS  = -DSTM32WB1Mxx -DUSE_HAL_DRIVER
BASE  = $(CPU) $(DEFS) -Os -g3 -std=gnu11 -ffunction-sections -fdata-sections --specs=nano.specs -MMD -MP
APP_CFLAGS = $(BASE) -Wall -Wextra -Wno-unused-parameter -Wno-missing-field-initializers
LIB_CFLAGS = $(BASE) -w

INC  = -ICore/Inc -IDrivers/BME68x -IDrivers/BME69x
INC += -I$(HAL)/Inc -I$(HAL)/Inc/Legacy -I$(CMSIS)/Device/ST/STM32WBxx/Include -I$(CMSIS)/Include
INC += -I$(WPAN) -I$(WPAN)/ble -I$(WPAN)/ble/core -I$(WPAN)/ble/core/auto -I$(WPAN)/ble/core/template
INC += -I$(WPAN)/interface/patterns/ble_thread -I$(WPAN)/interface/patterns/ble_thread/tl
INC += -I$(WPAN)/interface/patterns/ble_thread/shci -I$(WPAN)/utilities -I$(CUBE)/Utilities/sequencer
INC += -ISTM32_WPAN/App -ISTM32_WPAN/Target

LDFLAGS  = $(CPU) -TSTM32WB1MMCHX_FLASH.ld --specs=nosys.specs --specs=nano.specs
LDFLAGS += -Wl,--gc-sections -Wl,--no-warn-rwx-segments -Wl,-Map=$(BUILD)/$(TARGET).map -lc -lm

APP_SRCS = Core/Src/main.c Core/Src/stm32wbxx_it.c Core/Src/syscalls.c Core/Src/cfg.c \
           Core/Src/led.c Core/Src/vbat.c Core/Src/sensor.c Core/Src/power.c Core/Src/params.c Core/Src/datalog.c \
Core/Src/health.c \
           Core/Src/sens_bme68x.c Core/Src/sens_bme69x.c Core/Src/sens_bme280.c Core/Src/sens_bmp3.c Core/Src/sens_bmp5.c Core/Src/sens_aht.c \
           Core/Src/batt.c \
           STM32_WPAN/App/app_ble.c

LIB_SRCS = Drivers/BME68x/bme68x.c Drivers/BME69x/bme69x.c STM32_WPAN/Target/hw_ipcc.c \
  $(addprefix $(HAL)/Src/stm32wbxx_, hal.c hal_cortex.c hal_flash.c hal_flash_ex.c hal_gpio.c \
      hal_pwr.c hal_pwr_ex.c hal_rcc.c hal_rcc_ex.c hal_adc.c hal_adc_ex.c hal_dma.c hal_hsem.c \
      hal_i2c.c hal_i2c_ex.c hal_iwdg.c hal_rtc.c hal_rtc_ex.c) \
  $(CMSIS)/Device/ST/STM32WBxx/Source/Templates/system_stm32wbxx.c \
  $(WPAN)/interface/patterns/ble_thread/tl/tl_mbox.c \
  $(WPAN)/interface/patterns/ble_thread/tl/hci_tl.c \
  $(WPAN)/interface/patterns/ble_thread/tl/hci_tl_if.c \
  $(WPAN)/interface/patterns/ble_thread/tl/shci_tl.c \
  $(WPAN)/interface/patterns/ble_thread/tl/shci_tl_if.c \
  $(WPAN)/interface/patterns/ble_thread/shci/shci.c \
  $(WPAN)/ble/core/auto/ble_hci_le.c $(WPAN)/ble/core/auto/ble_gap_aci.c \
  $(WPAN)/ble/core/auto/ble_gatt_aci.c $(WPAN)/ble/core/auto/ble_hal_aci.c \
  $(WPAN)/ble/core/template/osal.c \
  $(CUBE)/Utilities/sequencer/stm32_seq.c $(WPAN)/utilities/otp.c $(WPAN)/utilities/stm_list.c

ASM_SRC = $(CMSIS)/Device/ST/STM32WBxx/Source/Templates/gcc/startup_stm32wb1mxx_cm4.s

APP_OBJS = $(addprefix $(BUILD)/,$(notdir $(APP_SRCS:.c=.o)))
LIB_OBJS = $(addprefix $(BUILD)/,$(notdir $(LIB_SRCS:.c=.o)))
ASM_OBJ  = $(BUILD)/startup_stm32wb1mxx_cm4.o

vpath %.c $(sort $(dir $(APP_SRCS) $(LIB_SRCS)))

.PHONY: all clean flash start-stack

all: $(BUILD)/$(TARGET).hex $(BUILD)/$(TARGET).bin
	@$(SZ) $(BUILD)/$(TARGET).elf

# image for the BLE_Ota loader (from 0x08007000; magic word last)
$(BUILD)/$(TARGET).bin: $(BUILD)/$(TARGET).elf
	$(CP) -O binary $< $@

$(BUILD)/$(TARGET).hex: $(BUILD)/$(TARGET).elf
	$(CP) -O ihex $< $@

$(BUILD)/$(TARGET).elf: $(APP_OBJS) $(LIB_OBJS) $(ASM_OBJ)
	$(CC) $^ $(LDFLAGS) -o $@

$(APP_OBJS): $(BUILD)/%.o: %.c | $(BUILD)
	$(CC) $(APP_CFLAGS) $(INC) -c $< -o $@

$(LIB_OBJS): $(BUILD)/%.o: %.c | $(BUILD)
	$(CC) $(LIB_CFLAGS) $(INC) -c $< -o $@

$(ASM_OBJ): $(ASM_SRC) | $(BUILD)
	$(CC) $(CPU) -x assembler-with-cpp -c $< -o $@

$(BUILD):
	mkdir -p $@

flash: $(BUILD)/$(TARGET).hex
	$(CLI) -c port=SWD freq=4000 mode=UR -w $< -v -rst

start-stack:
	$(CLI) -c port=SWD mode=UR -startwirelessstack

clean:
	rm -rf $(BUILD)

-include $(wildcard $(BUILD)/*.d)
