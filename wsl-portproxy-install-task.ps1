<#
    Registra uma tarefa agendada que roda o wsl-portproxy-1234.ps1 a cada
    logon, reapontando o portproxy para o IP novo da VM do WSL.

    Depois disto voce nao precisa rodar mais nada a mao apos um reboot.

    PRECISA SER RODADO COMO ADMINISTRADOR (uma unica vez).

    Uso:
      .\wsl-portproxy-install-task.ps1            # instala
      .\wsl-portproxy-install-task.ps1 -Remove    # desinstala
#>

[CmdletBinding()]
param(
    [string] $TaskName = 'WSL portproxy 1234',
    [string] $Script   = 'D:\llm\wsl-portproxy-1234.ps1',
    [switch] $Remove
)

$ErrorActionPreference = 'Continue'

$isAdmin = ([Security.Principal.WindowsPrincipal] `
    [Security.Principal.WindowsIdentity]::GetCurrent()
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    Write-Host "ERRO: rode num PowerShell como Administrador." -ForegroundColor Red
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
    exit 0
}

if (-not (Test-Path $Script)) {
    Write-Host "ERRO: nao encontrei $Script" -ForegroundColor Red
    exit 1
}

# Se ja existe, remove antes para que reinstalar nao falhe.
$existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($existing) {
    Write-Host "Tarefa ja existia - recriando ..."
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
}

# -WindowStyle Hidden para nao piscar um console a cada logon.
# -RunLevel Highest porque netsh portproxy e o firewall exigem elevacao.
$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument ('-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}"' -f $Script)

$trigger = New-ScheduledTaskTrigger -AtLogOn

$principal = New-ScheduledTaskPrincipal `
    -UserId "$env:USERDOMAIN\$env:USERNAME" `
    -RunLevel Highest

# O delay de 30s existe porque no logon a VM do WSL ainda pode nao ter
# subido; sem isso o `hostname -I` as vezes volta vazio e a tarefa falha.
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable

try {
    Register-ScheduledTask -TaskName $TaskName `
        -Action $action -Trigger $trigger `
        -Principal $principal -Settings $settings `
        -Description 'Reaponta o portproxy da porta 1234 para o IP atual da VM do WSL' `
        -ErrorAction Stop | Out-Null
} catch {
    Write-Host "ERRO ao registrar a tarefa: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# Atraso de 30s apos o logon. Precisa ser aplicado depois do registro,
# porque New-ScheduledTaskTrigger -AtLogOn nao aceita -RandomDelay/-Delay
# diretamente em todas as versoes.
try {
    $task = Get-ScheduledTask -TaskName $TaskName
    $task.Triggers[0].Delay = 'PT30S'
    Set-ScheduledTask -TaskName $TaskName -Trigger $task.Triggers[0] -ErrorAction Stop | Out-Null
    Write-Host "Atraso de 30s apos o logon aplicado."
} catch {
    Write-Host "AVISO: nao consegui aplicar o atraso de 30s: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host "       A tarefa funciona, mas pode falhar se o WSL ainda nao subiu no logon."
    Write-Host "       Nesse caso rode o wsl-portproxy-1234.ps1 a mao dessa vez."
}

Write-Host ""
Write-Host "Tarefa '$TaskName' registrada." -ForegroundColor Green
Write-Host ""
Write-Host "=== estado ==="
Get-ScheduledTask -TaskName $TaskName |
    Select-Object TaskName, State |
    Format-Table -AutoSize

Write-Host "Para testar agora, sem reiniciar:"
Write-Host "  Start-ScheduledTask -TaskName '$TaskName'"
Write-Host "  Get-ScheduledTaskInfo -TaskName '$TaskName' | Select-Object LastRunTime, LastTaskResult"
Write-Host "  (LastTaskResult = 0 significa sucesso)"
Write-Host ""
Write-Host "Para desinstalar:  .\wsl-portproxy-install-task.ps1 -Remove"
