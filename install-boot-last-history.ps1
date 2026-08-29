<#
    Faz o llama-server subir sozinho quando a maquina liga, SEM depender de
    alguem fazer login - a maquina e usada como servidor, acessada por SSH.

    Como: registra uma tarefa agendada disparada no boot (-AtStartup) que
    roda o start-last-history.bat /log, o qual escolhe o .bat mais recente
    de history\ na hora que roda. Trocar de config no qwen38.bat ja muda o
    que sobe no proximo boot, sem reinstalar nada.

    A tarefa roda como voce, com LogonType S4U: nao precisa guardar senha e
    nao precisa de sessao aberta. Como nao ha tela na sessao 0, a saida vai
    para D:\llm\logs\boot_<carimbo>.log.

    Tambem remove o atalho antigo da pasta Startup, se existir - ele so
    disparava no logon interativo, o que nao serve por SSH.

    PRECISA SER RODADO COMO ADMINISTRADOR (uma unica vez).
    Numa sessao SSH de usuario admin ja vale como elevado.

    Uso:
      .\install-boot-last-history.ps1            # instala
      .\install-boot-last-history.ps1 -Remove    # desinstala
      .\install-boot-last-history.ps1 -Status    # mostra a situacao
#>

[CmdletBinding()]
param(
    [string] $TaskName = 'llama-server no boot',
    [string] $Launcher = 'D:\llm\start-last-history.bat',
    [switch] $Remove,
    [switch] $Status
)

$ErrorActionPreference = 'Stop'

# Resquicio da primeira versao, que usava a pasta Startup.
$oldLink = Join-Path ([Environment]::GetFolderPath('Startup')) 'llama-server - ultima config.lnk'

if ($Status) {
    $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($t) {
        $i = Get-ScheduledTaskInfo -TaskName $TaskName
        Write-Host "Tarefa '$TaskName': $($t.State)" -ForegroundColor Green
        Write-Host "  ultima execucao : $($i.LastRunTime) (resultado $($i.LastTaskResult))"
        Write-Host "  roda como       : $($t.Principal.UserId) / $($t.Principal.LogonType)"
    } else {
        Write-Host "Tarefa '$TaskName' nao existe."
    }
    if (Test-Path $oldLink) {
        Write-Host "AVISO: ainda existe o atalho antigo no Startup: $oldLink" -ForegroundColor Yellow
    }
    exit 0
}

$isAdmin = ([Security.Principal.WindowsPrincipal] `
    [Security.Principal.WindowsIdentity]::GetCurrent()
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    Write-Host 'ERRO: rode num PowerShell como Administrador.' -ForegroundColor Red
    exit 1
}

if ($Remove) {
    $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($t) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Host "Tarefa '$TaskName' removida." -ForegroundColor Green
    } else {
        Write-Host "Tarefa '$TaskName' nao existe - nada a fazer."
    }
    if (Test-Path $oldLink) {
        Remove-Item $oldLink -Force
        Write-Host 'Atalho antigo do Startup removido.' -ForegroundColor Green
    }
    exit 0
}

if (-not (Test-Path $Launcher)) {
    Write-Host "ERRO: nao encontrei $Launcher" -ForegroundColor Red
    exit 1
}

if (Test-Path $oldLink) {
    Remove-Item $oldLink -Force
    Write-Host 'Atalho antigo do Startup removido (era so no logon).' -ForegroundColor DarkGray
}

if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
    Write-Host 'Tarefa ja existia - recriando ...'
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
}

$action = New-ScheduledTaskAction -Execute "$env:SystemRoot\system32\cmd.exe" `
    -Argument ('/c ""{0}" /log"' -f $Launcher) `
    -WorkingDirectory (Split-Path $Launcher -Parent)

# Meio minuto de folga: no boot o driver da NVIDIA e a pilha de rede ainda
# estao subindo, e o server faz bind em 0.0.0.0:1234.
$trigger = New-ScheduledTaskTrigger -AtStartup
$trigger.Delay = 'PT30S'

# S4U = roda como voce sem senha guardada e sem precisar de login.
# O nome sai da identidade do processo, e nao de %USERDOMAIN%\%USERNAME%:
# numa sessao SSH o USERDOMAIN vem como WORKGROUP e o registro falha com
# "nao foi feito mapeamento entre os nomes de conta e as identificacoes".
$me = [Security.Principal.WindowsIdentity]::GetCurrent().Name

# RunLevel Limited de proposito. Com Highest o servidor nasce elevado, e
# de uma sessao normal (o caso do SSH e do PowerShell do dia a dia) o
# Windows nega ler a linha de comando dele e nega mata-lo - o llm-server
# fica sem conseguir gerenciar o proprio server que subiu no boot.
# O llama-server nao precisa de elevacao: le arquivos locais e escuta
# numa porta alta.
$principal = New-ScheduledTaskPrincipal `
    -UserId $me `
    -LogonType S4U `
    -RunLevel Limited

# ExecutionTimeLimit 0 e o ponto critico: sem isso o Windows mataria o
# servidor depois de 3 dias no ar.
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit ([TimeSpan]::Zero)

try {
    Register-ScheduledTask -TaskName $TaskName `
        -Action $action -Trigger $trigger `
        -Principal $principal -Settings $settings `
        -Description 'Sobe o llama-server com o .bat mais recente de D:\llm\history no boot' `
        -ErrorAction Stop | Out-Null
} catch {
    Write-Host "ERRO ao registrar a tarefa: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

Write-Host "Tarefa '$TaskName' registrada." -ForegroundColor Green
Write-Host "  dispara : no boot, com 30s de atraso, sem precisar de login"
Write-Host "  roda    : $Launcher /log"
Write-Host "  log     : D:\llm\logs\boot_<carimbo>.log"
Write-Host ''
Write-Host 'Testar agora sem reiniciar:  schtasks /run /tn "' -NoNewline
Write-Host "$TaskName`""
Write-Host "Desfazer:                    .\install-boot-last-history.ps1 -Remove"
