<#
    Migra o WSL2 de NAT+portproxy para networkingMode=mirrored.

    PRECISA SER RODADO COMO ADMINISTRADOR. Uma unica vez.

    POR QUE ESTA MIGRACAO EXISTE
      O portproxy fazia o servico IP Helper (svchost) escutar em
      0.0.0.0:1234 no lado Windows, permanentemente. O llama-server do
      WINDOWS tenta o mesmo bind e morre - e morre ANTES de carregar o
      modelo, porque em server.cpp o ctx_http.start() vem antes do
      load_model. O sintoma e' o servidor sumir logo apos o banner
      inicial, sem nenhuma mensagem sobre o modelo.

      Em modo mirrored o WSL passa a partilhar as interfaces do host.
      Nao existe mais listener permanente na 1234: cada sistema faz o
      bind quando e' a sua vez, e o conflito deixa de existir.

    O QUE ESTE SCRIPT FAZ
      1. remove a tarefa agendada 'WSL portproxy 1234'
      2. remove o portproxy da porta 1234
      3. escreve %USERPROFILE%\.wslconfig com networkingMode=mirrored
      4. cria a regra de firewall do Hyper-V para a porta 1234
      5. roda `wsl --shutdown` para aplicar

    PARA REVERTER
      .\wsl-mirrored-setup.ps1 -Remove
      (apaga o .wslconfig e a regra Hyper-V; depois rode o
       wsl-portproxy-1234.ps1 se quiser o portproxy de volta)
#>

[CmdletBinding()]
param(
    [int]    $Port        = 1234,
    [string] $AllowFrom   = '192.168.18.0/24',
    [string] $TaskName    = 'WSL portproxy 1234',
    [string] $HvRuleName  = 'llama-server-1234-wsl',
    [switch] $Remove
)

# Nao usar 'Stop': netsh e wsl sao nativos e escrevem em stderr mesmo
# quando dao certo, o que viraria erro terminante no PowerShell 5.1.
$ErrorActionPreference = 'Continue'

$WSL_VMCREATOR = '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}'
$wslconfig     = "$env:USERPROFILE\.wslconfig"

$isAdmin = ([Security.Principal.WindowsPrincipal] `
    [Security.Principal.WindowsIdentity]::GetCurrent()
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "ERRO: rode num PowerShell como Administrador." -ForegroundColor Red
    exit 1
}

# ------------------------------------------------------------- reverter
if ($Remove) {
    Write-Host "Revertendo para NAT ..."
    if (Test-Path $wslconfig) {
        Remove-Item $wslconfig -Force
        Write-Host "  .wslconfig apagado"
    }
    $r = Get-NetFirewallHyperVRule -Name $HvRuleName -ErrorAction SilentlyContinue
    if ($r) {
        Remove-NetFirewallHyperVRule -Name $HvRuleName
        Write-Host "  regra Hyper-V removida"
    }
    wsl --shutdown
    Write-Host "Pronto. Rode wsl-portproxy-1234.ps1 se quiser o portproxy de volta." -ForegroundColor Green
    exit 0
}

# ------------------------------------------- 1. tarefa agendada
Write-Host "1. tarefa agendada"
$t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($t) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "   removida ('$TaskName')" -ForegroundColor Green
} else {
    Write-Host "   nao existia"
}

# ------------------------------------------- 2. portproxy
Write-Host "2. portproxy"
$before = (netsh interface portproxy show v4tov4 | Out-String)
if ($before -match "\s$Port\s") {
    netsh interface portproxy delete v4tov4 listenport=$Port listenaddress=0.0.0.0 2>$null | Out-Null
    Write-Host "   entrada da porta $Port removida" -ForegroundColor Green
} else {
    Write-Host "   nao havia entrada para a porta $Port"
}

# ------------------------------------------- 3. .wslconfig
Write-Host "3. .wslconfig"
if (Test-Path $wslconfig) {
    $cur = Get-Content $wslconfig -Raw
    if ($cur -match 'networkingMode\s*=\s*mirrored') {
        Write-Host "   ja estava em mirrored"
    } else {
        Copy-Item $wslconfig "$wslconfig.bak" -Force
        Write-Host "   backup em $wslconfig.bak" -ForegroundColor Yellow
        @('[wsl2]', 'networkingMode=mirrored') | Set-Content $wslconfig -Encoding ascii
        Write-Host "   reescrito" -ForegroundColor Green
    }
} else {
    @('[wsl2]', 'networkingMode=mirrored') | Set-Content $wslconfig -Encoding ascii
    Write-Host "   criado em $wslconfig" -ForegroundColor Green
}

# ------------------------------------------- 4. firewall do Hyper-V
Write-Host "4. firewall do Hyper-V"
# Em modo mirrored o trafego de entrada para a VM do WSL passa a ser
# filtrado pelo firewall do Hyper-V, e nao so pelo firewall normal do
# Windows. Sem esta regra o bind funciona mas a LAN nao alcanca.
$existing = Get-NetFirewallHyperVRule -Name $HvRuleName -ErrorAction SilentlyContinue
if ($existing) {
    Write-Host "   regra '$HvRuleName' ja existe"
} else {
    $made = $false
    # Preferir a versao restrita a LAN. Nem toda build aceita
    # -RemoteAddresses nesta cmdlet, por isso o fallback.
    try {
        New-NetFirewallHyperVRule -Name $HvRuleName -DisplayName "llama-server $Port (WSL)" `
            -VMCreatorId $WSL_VMCREATOR -Direction Inbound -Action Allow `
            -Protocol TCP -LocalPorts $Port -RemoteAddresses $AllowFrom `
            -ErrorAction Stop | Out-Null
        Write-Host "   criada, restrita a $AllowFrom" -ForegroundColor Green
        $made = $true
    } catch {
        Write-Host "   versao restrita falhou ($($_.Exception.Message))" -ForegroundColor Yellow
    }
    if (-not $made) {
        try {
            New-NetFirewallHyperVRule -Name $HvRuleName -DisplayName "llama-server $Port (WSL)" `
                -VMCreatorId $WSL_VMCREATOR -Direction Inbound -Action Allow `
                -Protocol TCP -LocalPorts $Port -ErrorAction Stop | Out-Null
            Write-Host "   criada SEM restricao de origem" -ForegroundColor Yellow
            Write-Host "   (a regra do firewall normal, restrita a $AllowFrom, continua valendo)"
        } catch {
            Write-Host "   ERRO ao criar a regra: $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

# ------------------------------------------- 5. aplicar
Write-Host "5. aplicando (wsl --shutdown)"
wsl --shutdown
Start-Sleep -Seconds 3
Write-Host "   feito" -ForegroundColor Green

Write-Host ""
Write-Host "=== estado ===" -ForegroundColor Cyan
Write-Host "portproxy (deve estar vazio):"
netsh interface portproxy show v4tov4
Write-Host ".wslconfig:"
Get-Content $wslconfig | ForEach-Object { "  $_" }
Write-Host ""
Write-Host "A porta $Port agora fica livre ate alguem faze-la bind."
Write-Host "Verifique com:  Get-NetTCPConnection -LocalPort $Port -State Listen"
Write-Host ""
Write-Host "Proximo passo: suba o servidor no Ubuntu e teste"
Write-Host "  http://localhost:$Port          (do Windows)"
Write-Host "  http://192.168.18.223:$Port     (de outro aparelho)"
