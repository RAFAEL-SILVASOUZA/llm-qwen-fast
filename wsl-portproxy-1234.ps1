<#
    Expoe o llama-server que roda dentro do WSL2 para a LAN.

    PRECISA SER RODADO COMO ADMINISTRADOR.

    Porque isto existe:
      O WSL2 em modo NAT vive numa rede privada (172.25.x). O servidor faz
      bind em 0.0.0.0:1234 DENTRO da VM, e o Windows so encaminha
      automaticamente o localhost. Nada expoe 192.168.18.223:1234 para a
      rede. Este script cria esse encaminhamento (netsh portproxy) e a
      regra de firewall correspondente.

    Porque precisa RODAR DE NOVO depois de reiniciar:
      O IP da VM do WSL muda quando ela reinicia (reboot do Windows ou
      `wsl --shutdown`). O portproxy guarda o IP antigo e para de
      funcionar. Rodar este script de novo reaponta para o IP atual.
      Para automatizar, veja o final deste arquivo.

    Uso:
      .\wsl-portproxy-1234.ps1            # cria/reaponta
      .\wsl-portproxy-1234.ps1 -Remove    # desfaz tudo
#>

[CmdletBinding()]
param(
    [int]    $Port      = 1234,
    [string] $Distro    = 'Ubuntu',

    # Restringe quem pode conectar. A Wi-Fi desta maquina esta
    # categorizada como Public, entao SEM esta restricao a porta ficaria
    # aberta em qualquer rede publica em que o notebook entrasse - e o
    # llama-server sobe com --agent e MCP proxy, sem API key.
    # Se a sua LAN mudar de faixa, ajuste aqui.
    [string] $AllowFrom = '192.168.18.0/24',

    [switch] $Remove
)

# NAO usar 'Stop' aqui. No PowerShell 5.1, um executavel nativo (netsh) que
# escreva qualquer coisa em stderr vira um ErrorRecord terminante, mesmo
# quando retorna exit 0. Os erros que importam sao checados explicitamente,
# via $LASTEXITCODE e try/catch.
$ErrorActionPreference = 'Continue'
$ruleName = "llama-server $Port (WSL)"

# --- exige elevacao -------------------------------------------------------
$isAdmin = ([Security.Principal.WindowsPrincipal] `
    [Security.Principal.WindowsIdentity]::GetCurrent()
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    Write-Host "ERRO: rode este script num PowerShell como Administrador." -ForegroundColor Red
    Write-Host "  (menu Iniciar -> PowerShell -> botao direito -> Executar como administrador)"
    exit 1
}

# --- desfazer -------------------------------------------------------------
if ($Remove) {
    Write-Host "Removendo portproxy da porta $Port ..."
    netsh interface portproxy delete v4tov4 listenport=$Port listenaddress=0.0.0.0 2>$null | Out-Null

    $r = Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
    if ($r) {
        Write-Host "Removendo regra de firewall '$ruleName' ..."
        Remove-NetFirewallRule -DisplayName $ruleName
    }
    Write-Host "Pronto - desfeito." -ForegroundColor Green
    exit 0
}

# --- descobre o IP atual da VM do WSL ------------------------------------
$raw = (& wsl -d $Distro -- hostname -I) -join ' '
$wslIp = $raw.Trim().Split(' ') |
    Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' } |
    Select-Object -First 1

if (-not $wslIp) {
    Write-Host "ERRO: nao consegui obter o IP da distro '$Distro'." -ForegroundColor Red
    Write-Host "      saida de 'hostname -I': [$raw]"
    exit 1
}
Write-Host "IP atual do WSL ($Distro): $wslIp"

# --- portproxy ------------------------------------------------------------
# O delete primeiro torna o script idempotente: rodar de novo reaponta em
# vez de falhar com "o objeto ja existe".
netsh interface portproxy delete v4tov4 listenport=$Port listenaddress=0.0.0.0 2>$null | Out-Null
netsh interface portproxy add v4tov4 `
    listenport=$Port listenaddress=0.0.0.0 `
    connectport=$Port connectaddress=$wslIp | Out-Null

if ($LASTEXITCODE -ne 0) {
    Write-Host "ERRO: netsh portproxy add falhou (exit $LASTEXITCODE)." -ForegroundColor Red
    Write-Host "      Confirme que o servico 'IP Helper' (iphlpsvc) esta a correr."
    exit 1
}
Write-Host "portproxy: 0.0.0.0:$Port -> ${wslIp}:$Port" -ForegroundColor Green

# --- firewall -------------------------------------------------------------
$rule = Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
if ($rule) {
    Write-Host "regra de firewall '$ruleName' ja existe"
} else {
    try {
        New-NetFirewallRule -DisplayName $ruleName `
            -Direction Inbound -Action Allow -Protocol TCP `
            -LocalPort $Port -Profile Any -RemoteAddress $AllowFrom `
            -ErrorAction Stop | Out-Null
        Write-Host "regra de firewall criada, aceitando so de $AllowFrom" -ForegroundColor Green
    } catch {
        Write-Host "ERRO ao criar a regra de firewall: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "      O portproxy ficou criado, mas o firewall vai barrar a LAN."
        exit 1
    }
}

# --- verificacao ----------------------------------------------------------
Write-Host ""
Write-Host "=== tabela portproxy ==="
netsh interface portproxy show v4tov4

Write-Host ""
Write-Host "=== teste ==="
$lanIp = (Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object { $_.IPAddress -like '192.168.*' } |
    Select-Object -First 1).IPAddress

foreach ($target in @('127.0.0.1', $lanIp)) {
    if (-not $target) { continue }
    try {
        $resp = Invoke-WebRequest -Uri "http://${target}:$Port/health" `
                    -TimeoutSec 4 -UseBasicParsing
        Write-Host ("  {0,-16} -> HTTP {1} {2}" -f $target, $resp.StatusCode, $resp.Content) -ForegroundColor Green
    } catch {
        Write-Host ("  {0,-16} -> FALHOU: {1}" -f $target, $_.Exception.Message) -ForegroundColor Yellow
    }
}

Write-Host ""
Write-Host "Se o teste em $lanIp falhou mas o 127.0.0.1 passou, o llama-server"
Write-Host "provavelmente nao esta a correr - suba-o e teste de novo."
Write-Host ""
Write-Host "Outros aparelhos da LAN usam:  http://${lanIp}:$Port"

<#
    ------------------------------------------------------------------
    OPCIONAL: reaplicar sozinho a cada logon
    ------------------------------------------------------------------
    O IP do WSL muda quando a VM reinicia. Para nao ter de rodar isto a
    mao, registe uma tarefa agendada (tambem num PowerShell elevado):

      $a = New-ScheduledTaskAction -Execute 'powershell.exe' `
             -Argument '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "D:\llm\wsl-portproxy-1234.ps1"'
      $t = New-ScheduledTaskTrigger -AtLogOn
      $p = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -RunLevel Highest
      Register-ScheduledTask -TaskName 'WSL portproxy 1234' -Action $a -Trigger $t -Principal $p

    Para remover a tarefa depois:
      Unregister-ScheduledTask -TaskName 'WSL portproxy 1234' -Confirm:$false

    ------------------------------------------------------------------
    ALTERNATIVA que dispensa tudo isto
    ------------------------------------------------------------------
    Criar C:\Users\PC\.wslconfig com:

        [wsl2]
        networkingMode=mirrored

    e rodar `wsl --shutdown`. O WSL passa a partilhar as interfaces do
    host e o bind em 0.0.0.0 fica visivel na LAN sem portproxy nenhum,
    para sempre. O custo: derruba tudo o que estiver a correr no WSL e
    muda a rede de TODAS as distros, incluindo a docker-desktop.
#>
