@echo off
:: Flash AirSensor firmware over ST-Link (SWD).
:: The BLE full stack must already be on the chip (it is on the TX_Beacon boards;
:: for a blank module run TX_Beacon\Prodact\ST_Link_final\flash_production.bat steps 1-3 first).
set "CLI=C:\Program Files\STMicroelectronics\STM32Cube\STM32CubeProgrammer\bin\STM32_Programmer_CLI.exe"
set "HEX=%~dp0build\AirSensor.hex"
if not exist "%HEX%" ( echo Build first: make & exit /b 1 )
"%CLI%" -c port=SWD freq=4000 mode=UR -w "%HEX%" -v -rst
