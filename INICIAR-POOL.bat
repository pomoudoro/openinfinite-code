@echo off
setlocal EnableExtensions
REM OpenInfinite Code - abrir direto no pool de tuneis (o mesmo que INICIAR.bat - 2 - 5 - 1, sem menus)
REM   duplo clique                    -> abre na ultima pasta usada
REM   arrastar uma pasta para ca      -> abre nessa pasta
REM   INICIAR-POOL.bat 24 [pasta]     -> abre 24 janelas, cada uma no seu tunel (1 a WPOOL_MAX, ate 32)
REM Precisa do pool ligado (Definicoes - Pool de tuneis) e de WIREGUARD como metodo de ligacao.
REM Com varias janelas: a 1a fica com o app Desktop, as outras abrem o OpenCode no terminal (CLI).
REM v2.66: as janelas abrem em ondas de 4 (25 s para a 1a, +20 s por onda, 5 s entre as da mesma
REM onda) e o numero e limitado pelas cotas vivas do pool (slots up em /64 distintas), nao pelo
REM numero de processos: duas janelas na mesma /64 dividem o mesmo limite.
REM v2.66.2: a janela principal sobe o pool (WPOOL_COUNT do config) e espera as cotas antes de abrir
REM as extras, entao a primeira janela ja nasce presa a um slot em vez de cair no egress direto.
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
echo(%~1| findstr /r /x "[1-9] [1-2][0-9] 3[0-2]" >nul && (
  set "JANELAS=%~1"
  shift
)
if not "%~1"=="" if exist "%~1\" set "PASTA=%~1"
if not defined PASTA if exist "%STATEDIR%\lastfolder.txt" set /p PASTA=<"%STATEDIR%\lastfolder.txt"
REM lastfolder.txt guarda o caminho entre aspas.
if defined PASTA set "PASTA=%PASTA:"=%"
if defined PASTA if exist "%PASTA%\" cd /d "%PASTA%"
REM Teto do pool: WPOOL_MAX no config.env manda mais que o pedido.
set "OCP_MAX="
if exist "%STATEDIR%\config.env" for /f "usebackq tokens=1,2 delims==" %%a in ("%STATEDIR%\config.env") do if /i "%%a"=="WPOOL_MAX" set "OCP_MAX=%%b"
if defined OCP_MAX if %JANELAS% GTR %OCP_MAX% set "JANELAS=%OCP_MAX%"
REM Pool desligado nas Definicoes: nao adianta subir, avisa e segue no egress atual.
set "OCP_EN="
if exist "%STATEDIR%\config.env" for /f "usebackq tokens=1,2 delims==" %%a in ("%STATEDIR%\config.env") do if /i "%%a"=="WPOOL_ENABLE" set "OCP_EN=%%b"
REM v2.66.2: a janela principal sobe o pool e espera as cotas antes de abrir as extras. Antes ela abria
REM a primeira em 25 s enquanto o pool levava ~2 min: a janela fazia claim, nao achava slot e caia no
REM egress direto. As janelas filhas (--espera) nao sobem nada.
if not defined ESPERA call :ocp_pool_up
REM Cotas vivas: limitar janelas ao que o pool entrega de fato (WPOOL_MAX=1 nao abre 24).
if %JANELAS% GTR 1 call :ocp_cotas
if defined ESPERA (
  echo   [pool] esta janela espera %ESPERA% s para a anterior abrir...
  timeout /t %ESPERA% /nobreak >nul
)
if %JANELAS% GTR 1 for /l %%I in (2,1,%JANELAS%) do call :abrir_extra %%I
call "%OCP_DIR%INICIAR.bat" --pool
exit /b %errorlevel%

REM Sobe o pool pelo config (WPOOL_COUNT) e espera pelo menos uma cota viva. O 'up' e sincrono e ja
REM grava o pool-status.json ao terminar; a espera cobre o caso de o daemon ainda estar subindo.
REM Sem cota nenhuma depois de ~3 min, nao abre N janelas no escuro: cai para 1 e avisa.
:ocp_pool_up
set "OCP_PS=%STATEDIR%\warp-pool.ps1"
if not exist "%OCP_PS%" exit /b 0
if "%OCP_EN%"=="0" (
  echo   [pool] pool desligado nas Definicoes ^(WPOOL_ENABLE=0^): seguindo no egress atual.
  echo   [pool] para abrir nos tuneis: POOL.bat up ^(ou Definicoes - Pool de tuneis^).
  exit /b 0
)
REM Pool ja de pe com cotas: nao repete a subida, que leva minutos e mexe nos slots.
call :ocp_read_cotas
if not defined COTAS set "COTAS=0"
if %COTAS% GEQ 1 (
  echo   [pool] %COTAS% cota^(s^) ja no ar.
  exit /b 0
)
echo   [pool] subindo os tuneis antes das janelas...
powershell -NoProfile -ExecutionPolicy Bypass -File "%OCP_PS%" -Action up -State "%STATEDIR%"
set /a OCP_T=0
:ocp_wait
call :ocp_read_cotas
if not defined COTAS set "COTAS=0"
if %COTAS% GEQ 1 (
  echo   [pool] %COTAS% cota^(s^) viva^(s^): abrindo as janelas.
  exit /b 0
)
set /a OCP_T+=1
if %OCP_T% GEQ 30 (
  echo   [pool] nenhuma cota viva depois da subida: abrindo 1 janela no egress atual.
  set "JANELAS=1"
  exit /b 0
)
timeout /t 6 /nobreak >nul
goto :ocp_wait

REM Le quantas cotas o pool tem de pe (slots up em /64 distintas). Sem pool lido, nao mexe.
:ocp_read_cotas
set "COTAS="
for /f "usebackq delims=" %%q in (`powershell -NoProfile -ExecutionPolicy Bypass -Command "try{$s=Get-Content -LiteralPath (Join-Path $env:LOCALAPPDATA 'opencode-infinite\pool\pool-status.json') -Raw -Encoding UTF8|ConvertFrom-Json; $q=[int]$s.quotaSlots; if($q -lt 1){$q=[int]$s.up}; if($q -gt 0){[string]$q}else{'0'}}catch{'0'}"`) do set "COTAS=%%q"
exit /b 0

:ocp_cotas
call :ocp_read_cotas
if not defined COTAS exit /b 0
if %COTAS% LSS 1 (
  echo   [pool] nenhuma cota viva ainda: o pool sobe em seguida e as janelas abrem em ondas.
  echo   [pool] acompanhe com: POOL.bat status
  exit /b 0
)
if %JANELAS% GTR %COTAS% (
  echo   [pool] %JANELAS% janelas pedidas, %COTAS% cotas vivas ^(/64 distintas^): abrindo %COTAS%.
  set "JANELAS=%COTAS%"
)
exit /b 0

REM Abre a janela N numa consola propria, em ondas de 4: 25 s para a primeira, +20 s por onda e
REM 5 s entre as janelas da mesma onda. 24 janelas comecam em ~2 min em vez de 10.
:abrir_extra
set /a "OCP_W=(%~1-2)/4"
set /a "OCP_S=(%~1-2)%%4"
set /a "OC_ESP=25+OCP_W*20+OCP_S*5"
start "OpenInfinite pool %~1" cmd /c call "%OCP_SELF%" --espera %OC_ESP% "%CD%"
exit /b 0
