@echo off
:: ---------------------------------------------------------------
::  Abre o ultimo .bat gerado em history\.
::
::  O qwen38.bat nomeia os arquivos como qwen38_yyyy-MM-dd_HH-mm.bat
::  (carimbo de formato fixo e ordenavel), entao a ordem alfabetica
::  decrescente ja e "do mais novo para o mais antigo".
::
::  Uso:
::    start-last-history.bat        roda nesta janela, saida na tela
::    start-last-history.bat /log   saida num arquivo em logs\
::
::  O /log e o que a tarefa de boot usa: la nao existe tela nenhuma
::  (a tarefa roda na sessao 0, antes de qualquer login).
:: ---------------------------------------------------------------
setlocal
set "HISTDIR=%~dp0history"
set "LOGDIR=%~dp0logs"

:: A tarefa de boot nao herda o PATH do seu usuario, e os .bat de
:: history chamam "llama-server" sem caminho. Garante que resolve.
set "LLAMABIN=C:\Projetos\llama-cpp\build\bin\Release"
if exist "%LLAMABIN%\llama-server.exe" set "PATH=%LLAMABIN%;%PATH%"

if not exist "%HISTDIR%" (
    echo ERRO: nao encontrei a pasta "%HISTDIR%".
    exit /b 1
)

:: Trava: nunca subir um segundo servidor em cima do que ja esta no ar
:: (senao os dois brigam pela porta 1234 e pela VRAM).
tasklist /fi "imagename eq llama-server.exe" /nh 2>nul | find /i "llama-server.exe" >nul
if not errorlevel 1 (
    echo Ja existe um llama-server rodando - nao vou subir outro.
    exit /b 0
)

set "LAST="
for /f "delims=" %%f in ('dir /b /a-d /o-n "%HISTDIR%\*.bat" 2^>nul') do (
    set "LAST=%%f"
    goto :found
)

echo Nenhum .bat em "%HISTDIR%" - nada para abrir.
exit /b 1

:found
echo Ultima config: %LAST%

if /i "%~1"=="/log" goto :comlog

:: Modo tela: call mantem tudo nesta mesma janela e o pause do proprio
:: .bat de history segura o console aberto quando o servidor cair.
call "%HISTDIR%\%LAST%"
exit /b %errorlevel%

:comlog
if not exist "%LOGDIR%" mkdir "%LOGDIR%"
for /f "usebackq delims=" %%i in (`powershell -NoProfile -Command "Get-Date -Format yyyy-MM-dd_HH-mm-ss"`) do set "STAMP=%%i"
set "LOGFILE=%LOGDIR%\boot_%STAMP%.log"

echo Log: %LOGFILE%

:: Cabecalho no log: e por ele que o llm-server descobre qual config subiu
:: quando nao consegue ler a linha de comando do processo.
>"%LOGFILE%" echo === config: %LAST% ===

:: O "< NUL" e para o pause do fim do .bat nao travar para sempre num
:: processo que nao tem teclado nenhum atras dele.
call "%HISTDIR%\%LAST%" < NUL >> "%LOGFILE%" 2>&1
exit /b %errorlevel%
