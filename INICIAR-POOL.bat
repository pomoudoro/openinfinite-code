@echo off
setlocal
REM OpenInfinite Code - abrir direto no pool de tuneis (o mesmo que INICIAR.bat - 2 - 5 - 1, sem menus)
REM   duplo clique                    -> abre na ultima pasta usada
REM   arrastar uma pasta para ca      -> abre nessa pasta
REM   INICIAR-POOL.bat 4 [pasta]      -> abre 4 janelas de uma vez, cada uma no seu tunel (1 a 8)
REM Precisa do pool ligado (Definicoes - Pool de tuneis) e de WIREGUARD como metodo de ligacao.
REM Com varias janelas: a 1a fica com o app Desktop, as outras abrem o OpenCode no terminal (CLI).
REM O shift desloca tambem o %0: guarda o caminho deste arquivo antes de ler os argumentos.
set "OCP_SELF=%~f0"
set "OCP_DIR=%~dp0"
set "STATEDIR=%LOCALAPPDATA%\opencode-infinite"
set "PASTA="
set "JANELAS=1"
set "ESPERA="
REM --espera S: uso interno das janelas extras (esperam S segundos para nao disputar o Desktop).
if /i "%~1"=="--espera" (
  set "ESPERA=%~2"
  shift
  shift
)
echo(%~1| findstr /r /x "[1-8]" >nul && (
  set "JANELAS=%~1"
  shift
)
if not "%~1"=="" if exist "%~1\" set "PASTA=%~1"
if not defined PASTA if exist "%STATEDIR%\lastfolder.txt" set /p PASTA=<"%STATEDIR%\lastfolder.txt"
REM lastfolder.txt guarda o caminho entre aspas.
if defined PASTA set "PASTA=%PASTA:"=%"
if defined PASTA if exist "%PASTA%\" cd /d "%PASTA%"
if defined ESPERA (
  echo   [pool] esta janela espera %ESPERA% s para a anterior abrir...
  timeout /t %ESPERA% /nobreak >nul
)
if %JANELAS% GTR 1 for /l %%I in (2,1,%JANELAS%) do call :abrir_extra %%I
call "%OCP_DIR%INICIAR.bat" --pool
exit /b %errorlevel%

REM Abre a janela N numa consola propria, 25 s depois da anterior.
:abrir_extra
set /a "OC_ESP=(%~1-1)*25"
start "OpenInfinite pool %~1" cmd /c call "%OCP_SELF%" --espera %OC_ESP% "%CD%"
exit /b 0
