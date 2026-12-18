@echo off
setlocal EnableExtensions
REM OpenInfinite Code - entrada unica: launcher, instalador, pool e fila.
REM   duplo clique / INICIAR.bat             -> launcher (menu)
REM   INICIAR.bat <args>                     -> repassa ao launcher (ex.: --auto, --run)
REM   INICIAR.bat --pool [N] [pasta]         -> abre direto no pool (1 a 32 janelas)
REM   INICIAR.bat instalar [-Sim] ...        -> instala/atualiza (antigo INSTALAR.bat)
REM   INICIAR.bat pool [comando]             -> menu/comandos do pool (antigo POOL.bat)
REM   INICIAR.bat fila ...                   -> fila de pedidos (antigo FILA.bat)
REM Caminho recomendado no menu: 2 - 5 - 1 (pool de tuneis; sem o pool: 2 - 1 - 1)
REM   [2] Launch OpenCode -> [5] WIREGUARD -> [1] New IP and start OpenCode
REM O pool precisa estar ligado nas Definicoes (WPOOL_ENABLE=1). O modo --pool forca
REM EGRESS=WIREGUARD no launcher; nao precisa do app WireGuard nem de arquivos .conf.
set "OCP_SELF=%~f0"
set "OCP_DIR=%~dp0"
set "STATEDIR=%LOCALAPPDATA%\opencode-infinite"
set "APPDIR=%STATEDIR%\app"
set "APPBAT=%APPDIR%\OpenCode Infinite.bat"
set "SRC=%~dp0launcher"
set "PS=powershell -NoProfile -ExecutionPolicy Bypass"
set "OCP_CMD=%~1"

if /i "%OCP_CMD%"=="instalar" goto :dispatch_instalar
if /i "%OCP_CMD%"=="install" goto :dispatch_instalar
if /i "%OCP_CMD%"=="--install" goto :dispatch_instalar
if /i "%OCP_CMD%"=="pool" goto :dispatch_pool
if /i "%OCP_CMD%"=="fila" goto :dispatch_fila
if /i "%OCP_CMD%"=="--pool" goto :dispatch_pool_launch

REM Sem subcomando (ou com argumentos do launcher): garante a instalacao, sincroniza e abre.
call :ensure_installed
if errorlevel 1 exit /b 1
call :sync_install
call "%APPBAT%" %*
exit /b %errorlevel%

:dispatch_instalar
shift
call :instalar_main %1 %2 %3 %4 %5 %6 %7 %8 %9
exit /b %errorlevel%

:instalar_main
title OpenInfinite Code - instalador
REM Instala/atualiza o OpenInfinite Code. Pode rodar de novo quando quiser (git pull + INICIAR.bat instalar).
REM Opcoes: -Sim (responde sim para tudo)   -SemDependencias (pula Python/Node/WARP/Desktop)
%PS% -File "%OCP_DIR%scripts\instalar.ps1" %*
set "RC=%errorlevel%"
echo.
pause
exit /b %RC%

:ensure_installed
if exist "%APPBAT%" exit /b 0
echo OpenInfinite Code ainda nao esta instalado. Abrindo o instalador...
%PS% -File "%OCP_DIR%scripts\instalar.ps1"
echo.
pause
if not exist "%APPBAT%" (
  echo Instalacao nao concluida. Rode INICIAR.bat instalar e veja as mensagens.
  exit /b 1
)
exit /b 0

:sync_install
REM Depois de um "git pull", a copia instalada e atualizada com os arquivos desta pasta.
for %%F in ("OpenCode Infinite.bat" "resume-runner.ps1" "desktop-resume.ps1" "resume-target.py") do (
  fc /b "%SRC%\%%~F" "%APPDIR%\%%~F" >nul 2>&1 || (
    echo   atualizando %%~F na copia instalada...
    copy /y "%SRC%\%%~F" "%APPDIR%\%%~F" >nul
  )
)
REM Scripts do pool e da fila ficam na raiz do estado, nao em app.
for %%F in ("warp-pool.ps1" "multi-dispatcher.ps1" "queue-add.ps1" "device-reset.ps1") do (
  fc /b "%SRC%\%%~F" "%STATEDIR%\%%~F" >nul 2>&1 || (
    echo   atualizando %%~F na copia instalada...
    copy /y "%SRC%\%%~F" "%STATEDIR%\%%~F" >nul
  )
)
REM Traducoes: o launcher le %STATEDIR%\lang\*.json.
if exist "%STATEDIR%\lang\" for %%F in ("%SRC%\langs\*.json") do (
  fc /b "%%~fF" "%STATEDIR%\lang\%%~nxF" >nul 2>&1 || (
    echo   atualizando traducao %%~nxF...
    copy /y "%%~fF" "%STATEDIR%\lang\%%~nxF" >nul
  )
)
exit /b 0

:dispatch_fila
shift
call :fila_main %1 %2 %3 %4 %5 %6 %7 %8 %9
exit /b %errorlevel%

:fila_main
call :ensure_installed
if errorlevel 1 exit /b 1
call :sync_install
set "ADDPS=%STATEDIR%\queue-add.ps1"
set "DISPPS=%STATEDIR%\multi-dispatcher.ps1"

if "%~1"=="" goto :fila_sem_args
if /i "%~1"=="-h" goto :fila_uso
if /i "%~1"=="-?" goto :fila_uso
if /i "%~1"=="/?" goto :fila_uso
if /i "%~1"=="-File" goto :fila_add_file
if /i "%~1"=="--file" goto :fila_add_file
if /i "%~1"=="dispatcher" goto :fila_dispatcher
if /i "%~1"=="-Dispatcher" goto :fila_dispatcher

REM Junta todos os argumentos num so prompt, preservando espacos de argumentos entre aspas.
set "OCP_PROMPT=%~1"
:fila_prompt_loop
shift
if "%~1"=="" goto :fila_send_prompt
set "OCP_PROMPT=%OCP_PROMPT% %~1"
goto :fila_prompt_loop
:fila_send_prompt
%PS% -File "%ADDPS%" -Prompt "%OCP_PROMPT%"
exit /b %errorlevel%

:fila_add_file
if "%~2"=="" goto :fila_uso
%PS% -File "%ADDPS%" -File "%~2"
exit /b %errorlevel%

:fila_dispatcher
%PS% -File "%DISPPS%" -Count 4 -Project "%CD%" -Pool auto
exit /b %errorlevel%

:fila_uso
echo Uso: INICIAR.bat fila "prompt"              - adiciona um prompt a fila
echo       INICIAR.bat fila -File prompts.txt   - adiciona um prompt por linha
echo       INICIAR.bat fila dispatcher          - inicia o dispatcher (consome a fila)
exit /b 0

:fila_sem_args
call :fila_uso
echo.
pause
exit /b 0

:dispatch_pool
shift
call :pool_main %1 %2 %3 %4 %5 %6 %7 %8 %9
exit /b %errorlevel%

:clear_pool_env
REM Um launcher aberto exporta WPOOL_* para os filhos. Limpar evita que valores antigos vencem o
REM config.env/config.json e subam o numero errado de slots.
for /f "tokens=1 delims==" %%v in ('set WPOOL_ 2^>nul') do set "%%v="
exit /b 0

:pool_main
call :ensure_installed
if errorlevel 1 exit /b 1
call :sync_install
call :clear_pool_env
set "POOLPS=%STATEDIR%\warp-pool.ps1"
set "FROMMENU="

if not exist "%POOLPS%" (
  echo warp-pool.ps1 nao encontrado em %STATEDIR%
  echo Rode INICIAR.bat instalar antes de usar o pool.
  goto :pool_sem_pool
)

if "%~1"=="" goto :pool_menu
set "OP=%~1"
if /i "%OP%"=="status" goto :pool_do_status
if /i "%OP%"=="up" goto :pool_do_up
if /i "%OP%"=="down" goto :pool_do_down
if /i "%OP%"=="rotate" goto :pool_do_rotate
if /i "%OP%"=="claim" goto :pool_do_claim
if /i "%OP%"=="release" goto :pool_do_release
if /i "%OP%"=="ver" goto :pool_do_logs
if /i "%OP%"=="logs" goto :pool_do_logs
if /i "%OP%"=="stats" goto :pool_do_stats
if /i "%OP%"=="diagnose" goto :pool_do_diag
if /i "%OP%"=="painel" goto :pool_do_painel
if /i "%OP%"=="dashboard" goto :pool_do_painel
if /i "%OP%"=="limpar" goto :pool_do_limpar
if /i "%OP%"=="-h" goto :pool_help
if /i "%OP%"=="/?" goto :pool_help
echo Comando desconhecido: %OP%
call :pool_help
exit /b 1

:pool_menu
cls
echo === Pool de egress WARP (WPOOL) ===
echo   1 - status (slots, IPs, health)
echo   2 - up (sobe os slots)
echo   3 - down (desliga os slots)
echo   4 - rotate ^<n^> (troca o IP do slot n)
echo   5 - claim ^<instancia^> (reserva um slot)
echo   6 - release ^<instancia^> (libera o slot)
echo   7 - ver logs (status e eventos)
echo   8 - stats (familias de IP boas e queimadas, duracao dos IPs)
echo   9 - painel (abre no navegador: tuneis, familias, trocas)
echo   D - diagnose (o limite segue o IP ou o tempo? saidas novas x reaproveitadas)
echo   L - limpar (arquiva copias antigas da pasta de estado; nao apaga nada)
echo   0 - sair
set "OP="
set /p "OP=Escolha: "
set "FROMMENU=1"
if "%OP%"=="1" goto :pool_do_status
if "%OP%"=="2" goto :pool_do_up
if "%OP%"=="3" goto :pool_do_down
if "%OP%"=="4" goto :pool_do_rotate
if "%OP%"=="5" goto :pool_do_claim
if "%OP%"=="6" goto :pool_do_release
if "%OP%"=="7" goto :pool_do_logs
if "%OP%"=="8" goto :pool_do_stats
if "%OP%"=="9" goto :pool_do_painel
if /i "%OP%"=="D" goto :pool_do_diag
if /i "%OP%"=="L" goto :pool_do_limpar
if "%OP%"=="0" exit /b 0
goto :pool_menu

:pool_help
echo Uso: INICIAR.bat pool ^<status^|up^|down^|rotate n^|claim instancia^|release instancia^|ver logs^|stats^|diagnose^|painel^|limpar^>
exit /b 0

:pool_sem_pool
if "%~1"=="" pause
exit /b 1

:pool_do_status
%PS% -File "%POOLPS%" -Action status -State "%STATEDIR%"
goto :pool_fim

:pool_do_up
if not "%~2"=="" (
  %PS% -File "%POOLPS%" -Action up -Count %~2 -State "%STATEDIR%"
) else (
  %PS% -File "%POOLPS%" -Action up -State "%STATEDIR%"
)
goto :pool_fim

:pool_do_down
%PS% -File "%POOLPS%" -Action down -State "%STATEDIR%"
goto :pool_fim

:pool_do_rotate
set "N=%~2"
if defined FROMMENU if "%N%"=="" set /p "N=Numero do slot: "
if "%N%"=="" (
  echo Uso: INICIAR.bat pool rotate ^<n^>
  goto :pool_fim
)
%PS% -File "%POOLPS%" -Action rotate -Slot %N% -State "%STATEDIR%"
goto :pool_fim

:pool_do_claim
set "INST=%~2"
if defined FROMMENU if "%INST%"=="" set /p "INST=Instancia: "
if "%INST%"=="" (
  echo Uso: INICIAR.bat pool claim ^<instancia^>
  goto :pool_fim
)
%PS% -File "%POOLPS%" -Action claim -Instance "%INST%" -State "%STATEDIR%"
goto :pool_fim

:pool_do_release
set "INST=%~2"
if defined FROMMENU if "%INST%"=="" set /p "INST=Instancia: "
if "%INST%"=="" (
  echo Uso: INICIAR.bat pool release ^<instancia^>
  goto :pool_fim
)
%PS% -File "%POOLPS%" -Action release -Instance "%INST%" -State "%STATEDIR%"
goto :pool_fim

:pool_do_logs
if exist "%STATEDIR%\pool\pool-status.json" (
  %PS% -Command "Get-Content -LiteralPath '%STATEDIR%\pool\pool-status.json' -Tail 40"
)
if exist "%STATEDIR%\recovery-events.jsonl" (
  %PS% -Command "Get-Content -LiteralPath '%STATEDIR%\recovery-events.jsonl' -Tail 15"
)
goto :pool_fim

:pool_do_stats
%PS% -File "%POOLPS%" -Action stats -State "%STATEDIR%"
goto :pool_fim

REM v2.65: responde se o limite segue a saida (IP) ou o tempo/conta, comparando quanto duraram as
REM saidas novas e as reaproveitadas no rotation-history.jsonl.
:pool_do_diag
%PS% -File "%POOLPS%" -Action diagnose -State "%STATEDIR%"
goto :pool_fim

REM Arquiva copias antigas da pasta de estado e mostra o que ocupa espaco em backup\. Nao apaga nada.
:pool_do_limpar
%PS% -File "%POOLPS%" -Action tidy -State "%STATEDIR%"
goto :pool_fim

REM O vigia regrava o painel a cada ciclo e a pagina recarrega sozinha a cada 30 s.
:pool_do_painel
%PS% -File "%POOLPS%" -Action dashboard -State "%STATEDIR%"
goto :pool_fim

:pool_fim
if defined FROMMENU goto :pool_menu_pause
exit /b %errorlevel%

:pool_menu_pause
pause
goto :pool_menu

:dispatch_pool_launch
shift
call :pool_launch_main %1 %2 %3 %4 %5 %6 %7 %8 %9
exit /b %errorlevel%

:pool_launch_main
call :ensure_installed
if errorlevel 1 exit /b 1
call :sync_install
call :clear_pool_env
REM OpenInfinite Code - abrir direto no pool de tuneis (o mesmo que o menu 2 - 5 - 1, sem menus)
REM   INICIAR.bat --pool                  -> abre na ultima pasta usada
REM   INICIAR.bat --pool 24 [pasta]       -> abre 24 janelas, cada uma no seu tunel (1 a WPOOL_MAX, ate 32)
REM O pool precisa estar ligado (WPOOL_ENABLE=1); este modo forca EGRESS=WIREGUARD no launcher.
REM Com varias janelas: a 1a fica com o app Desktop, as outras abrem o OpenCode no terminal (CLI).
REM v2.66: as janelas abrem em ondas de 4 (25 s para a 1a extra, +20 s por onda, 5 s entre as da
REM mesma onda) e o numero e limitado pelas cotas vivas do pool (slots up em /64 distintas), nao
REM pelo numero de processos: duas janelas na mesma /64 dividem o mesmo limite.
REM v2.66.2: a janela principal sobe o pool (WPOOL_COUNT do config) e espera as cotas antes de abrir
REM as extras, entao a primeira janela ja nasce presa a um slot em vez de cair no egress direto.
set "PASTA="
set "JANELAS=1"
set "ESPERA="
if /i "%~1"=="--espera" goto :pl_espera
echo(%~1| findstr /r /x "[1-9] [1-2][0-9] 3[0-2]" >nul
if errorlevel 1 goto :pl_not_count
set "JANELAS=%~1"
if not "%~2"=="" if exist "%~2\" set "PASTA=%~2"
goto :pl_args_done
:pl_not_count
if not "%~1"=="" if exist "%~1\" set "PASTA=%~1"
goto :pl_args_done
:pl_espera
set "ESPERA=%~2"
if not "%~3"=="" if exist "%~3\" set "PASTA=%~3"
:pl_args_done
if not defined PASTA if exist "%STATEDIR%\lastfolder.txt" set /p PASTA=<"%STATEDIR%\lastfolder.txt"
REM lastfolder.txt guarda o caminho entre aspas.
if defined PASTA set "PASTA=%PASTA:"=%"
if defined PASTA if exist "%PASTA%\" cd /d "%PASTA%"
REM Teto do pool: WPOOL_MAX no config.env manda mais que o pedido.
set "OCP_MAX="
if exist "%STATEDIR%\config.env" for /f "usebackq tokens=1,2 delims==" %%a in ("%STATEDIR%\config.env") do if /i "%%a"=="WPOOL_MAX" set "OCP_MAX=%%b"
if not defined OCP_MAX goto :pl_cap_done
if %JANELAS% LEQ %OCP_MAX% goto :pl_cap_done
echo   [pool] %JANELAS% janela^(s^) pedida^(s^), mas WPOOL_MAX=%OCP_MAX% no config: abrindo %OCP_MAX%.
set "JANELAS=%OCP_MAX%"
:pl_cap_done
REM Pool desligado nas Definicoes: nao adianta subir, avisa e segue no egress atual.
set "OCP_EN="
if exist "%STATEDIR%\config.env" for /f "usebackq tokens=1,2 delims==" %%a in ("%STATEDIR%\config.env") do if /i "%%a"=="WPOOL_ENABLE" set "OCP_EN=%%b"
REM v2.66.2: a janela principal sobe o pool e espera as cotas antes de abrir as extras. Antes ela abria
REM a primeira em 25 s enquanto o pool levava ~2 min: a janela fazia claim, nao achava slot e caia no
REM egress direto. As janelas filhas (--espera) nao sobem nada.
if not defined ESPERA call :pl_pool_up
REM Cotas vivas: limitar janelas ao que o pool entrega de fato (WPOOL_MAX=1 nao abre 24).
if %JANELAS% GTR 1 call :pl_cotas
if defined ESPERA (
  echo   [pool] esta janela espera %ESPERA% s para a anterior abrir...
  timeout /t %ESPERA% /nobreak >nul
)
if %JANELAS% GTR 1 for /l %%I in (2,1,%JANELAS%) do call :pl_abrir_extra %%I
call "%APPBAT%" --pool
exit /b %errorlevel%

REM Sobe o pool pelo config (WPOOL_COUNT) e espera pelo menos uma cota viva. O 'up' e sincrono e ja
REM grava o pool-status.json ao terminar; a espera cobre o caso de o daemon ainda estar subindo.
REM Sem cota nenhuma depois de ~3 min, nao abre N janelas no escuro: cai para 1 e avisa.
:pl_pool_up
set "OCP_PS=%STATEDIR%\warp-pool.ps1"
if not exist "%OCP_PS%" exit /b 0
if "%OCP_EN%"=="0" (
  echo   [pool] pool desligado nas Definicoes ^(WPOOL_ENABLE=0^): seguindo no egress atual.
  echo   [pool] para abrir nos tuneis: INICIAR.bat pool up ^(ou Definicoes - Pool de tuneis^).
  set "JANELAS=1"
  exit /b 0
)
REM Pool ja de pe com cotas: nao repete a subida, que leva minutos e mexe nos slots.
call :pl_read_cotas
if not defined COTAS set "COTAS=0"
if %COTAS% GEQ 1 (
  echo   [pool] %COTAS% cota^(s^) ja no ar.
  exit /b 0
)
echo   [pool] subindo os tuneis antes das janelas...
%PS% -File "%OCP_PS%" -Action up -State "%STATEDIR%"
set /a OCP_T=0
:pl_wait
call :pl_read_cotas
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
goto :pl_wait

REM Le quantas cotas o pool tem de pe (slots up em /64 distintas). Sem pool lido, nao mexe.
:pl_read_cotas
set "COTAS="
for /f "usebackq delims=" %%q in (`powershell -NoProfile -ExecutionPolicy Bypass -Command "try{$s=Get-Content -LiteralPath (Join-Path $env:LOCALAPPDATA 'opencode-infinite\pool\pool-status.json') -Raw -Encoding UTF8|ConvertFrom-Json; $q=[int]$s.quotaSlots; if($q -lt 1){$q=[int]$s.up}; if($q -gt 0){[string]$q}else{'0'}}catch{'0'}"`) do set "COTAS=%%q"
exit /b 0

:pl_cotas
call :pl_read_cotas
if not defined COTAS exit /b 0
if %COTAS% LSS 1 (
  echo   [pool] nenhuma cota viva ainda: abrindo 1 janela no egress atual.
  echo   [pool] acompanhe com: INICIAR.bat pool status
  set "JANELAS=1"
  exit /b 0
)
if %JANELAS% GTR %COTAS% (
  echo   [pool] %JANELAS% janelas pedidas, %COTAS% cotas vivas ^(/64 distintas^): abrindo %COTAS%.
  set "JANELAS=%COTAS%"
)
exit /b 0

REM Abre a janela N numa consola propria, em ondas de 4: 25 s para a primeira, +20 s por onda e
REM 5 s entre as janelas da mesma onda. 24 janelas comecam em ~2 min em vez de 10.
:pl_abrir_extra
set /a "OCP_W=(%~1-2)/4"
set /a "OCP_S=(%~1-2)%%4"
set /a "OC_ESP=25+OCP_W*20+OCP_S*5"
start "OpenInfinite pool %~1" cmd /c call "%OCP_SELF%" --pool --espera %OC_ESP% "%CD%"
exit /b 0
