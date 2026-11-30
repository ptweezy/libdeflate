@echo off
rem btlab.bat ARCH OUTDIR  (test-only)
rem Builds the Huffman tree builder lab (btlab.c) with MSVC, /O2, and keeps
rem its assembly listing.
setlocal
set ARCH=%1
set OUT=%~2
set HERE=%~dp0
for /f "usebackq delims=" %%i in (`"%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -property installationPath`) do set VS=%%i
call "%VS%\VC\Auxiliary\Build\vcvarsall.bat" %ARCH% || exit /b 1
if not exist "%OUT%" mkdir "%OUT%"
cl /nologo /O2 /W3 /Fo"%OUT%\\" /Fe"%OUT%\btlab.exe" /FAs /Fa"%OUT%\btlab.asm" "%HERE%btlab.c" || exit /b 1
echo BUILD_OK %ARCH%
