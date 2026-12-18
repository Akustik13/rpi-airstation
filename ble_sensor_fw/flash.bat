@echo off
:: Flash AirSensor over ST-Link (SWD): OTA loader (0x08000000) + firmware (0x08007000).
:: Erases pages 0..41 only: settings (0x08021800) and the data log (pages 42..66) stay.
:: After this the tag is updated over Bluetooth (tools\airsensor_ota.py, station web panel, app).
:: The BLE full stack must already be on the chip (it is on the TX_Beacon boards;
:: for a blank module run TX_Beacon\Prodact\ST_Link_final\flash_production.bat steps 1-3 first).
set "CLI=C:\Program Files\STMicroelectronics\STM32Cube\STM32CubeProgrammer\bin\STM32_Programmer_CLI.exe"
set "APP=%~dp0build\AirSensor.hex"
if not exist "%APP%" for %%f in ("%~dp0release\AirSensor-*.hex") do set "APP=%%f"
set "LDR=%~dp0loader\build\AirSensorLoader.hex"
if not exist "%LDR%" set "LDR=%~dp0release\AirSensorLoader.hex"
if not exist "%APP%" ( echo Build first: make & exit /b 1 )
if not exist "%LDR%" ( echo Build the loader first: make -C loader & exit /b 1 )
echo Loader:   %LDR%
echo Firmware: %APP%
"%CLI%" -c port=SWD freq=4000 mode=UR -e [0 41] -w "%LDR%" -v -w "%APP%" -v -rst
