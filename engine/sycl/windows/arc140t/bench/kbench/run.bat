@echo off
rem Builds and runs kbench with Intel oneAPI DPC++ (default install paths; edit if yours differ).
cd /d "%~dp0"
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 11
call "C:\Program Files (x86)\Intel\oneAPI\setvars.bat" --force >nul || exit /b 12
if not exist kbench.exe icx -fsycl -O2 /EHsc kbench.cpp -o kbench.exe || exit /b 21
kbench.exe %*
