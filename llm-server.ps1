<#
    llm-server - gerencia o llama-server desta maquina.

    Feito para uso via SSH (o sshd daqui cai no cmd.exe, entao o ponto de
    entrada e o llm-server.cmd em C:\Users\PC\bin, que so chama este .ps1).

    Fluxo:
      1. Procura llama-server.exe rodando. Se achar, mostra e pergunta se
         derruba. Se voce disser que nao, o comando encerra sem mexer em nada.
      2. Sem nada rodando (ou depois de derrubar), pergunta se e um server
         novo. "Sim" abre o qwen38.bat (o assistente de configuracao).
         "Nao" lista os tres .bat mais recentes de history\ para escolher.

    Derrubar mata o llama-server E o cmd.exe que o abriu - senao sobra uma
    janela travada no "pause" do final do .bat. Nunca mata processo que
    seja ancestral desta sessao, entao rodar por SSH e seguro.

    Uso:
      llm-server
#>

[CmdletBinding()]
param(
    [string] $ProjectDir = 'D:\llm'
)

$ErrorActionPreference = 'Stop'

$MainBat = Join-Path $ProjectDir 'qwen38.bat'
$HistDir = Join-Path $ProjectDir 'history'
$LogDir  = Join-Path $ProjectDir 'logs'

# ------------------------------------------------------------------
#  Helpers
# ------------------------------------------------------------------

function Write-Title([string] $Text) {
    Write-Host ''
    Write-Host "== $Text" -ForegroundColor Cyan
    Write-Host ''
}

# PIDs da propria cadeia (este powershell, o cmd que o chamou, o sshd...).
# Serve de trava para nunca nos matarmos ao limpar o cmd.exe pai do server.
function Get-AncestorPids {
    $ids = @()
    $cur = $PID
    for ($i = 0; $i -lt 20 -and $cur; $i++) {
        $ids += [int] $cur
        $p = Get-CimInstance Win32_Process -Filter "ProcessId=$cur" -ErrorAction SilentlyContinue
        if (-not $p) { break }
        $cur = $p.ParentProcessId
    }
    return $ids
}

function Get-LlamaServers {
    $procs = @(Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" -ErrorAction SilentlyContinue)
    $out = @()

    foreach ($p in $procs) {
        # CommandLine vem VAZIO quando o processo roda com privilegio maior
        # que o desta sessao. Nesse caso nao da para ler nada dele - os
        # dados sao remontados abaixo, pela porta e pelo log.
        $cl        = [string] $p.CommandLine
        $semAcesso = [string]::IsNullOrEmpty($cl)

        $alias = if ($cl -match '--alias\s+"([^"]+)"') { $Matches[1] } else { '?' }
        $port  = if ($cl -match '--port\s+(\d+)')      { $Matches[1] } else { '?' }
        $ctx   = if ($cl -match '\s-c\s+(\d+)')        { $Matches[1] } else { '?' }

        # A porta sai da tabela TCP, que qualquer sessao pode consultar.
        if ($port -eq '?') {
            $conn = Get-NetTCPConnection -OwningProcess $p.ProcessId -State Listen -ErrorAction SilentlyContinue |
                    Select-Object -First 1
            if ($conn) { $port = [string] $conn.LocalPort }
        }

        # O .bat de origem aparece na linha de comando do cmd.exe pai.
        $bat    = ''
        $parent = Get-CimInstance Win32_Process -Filter "ProcessId=$($p.ParentProcessId)" -ErrorAction SilentlyContinue
        if ($parent -and $parent.CommandLine -match '([^"]+\.bat)') {
            $bat = Split-Path $Matches[1] -Leaf
        }
        if ($bat -eq '' -or $bat -eq 'start-last-history.bat') {
            $found = Resolve-ConfigFromHistory $alias $ctx
            if ($found) { $bat = $found }
        }

        $up = (Get-Date) - $p.CreationDate

        $obj = [pscustomobject]@{
            ProcessId  = [int] $p.ProcessId
            ParentId   = [int] $p.ParentProcessId
            ParentName = if ($parent) { [string] $parent.Name } else { '' }
            Alias      = $alias
            Port       = $port
            Ctx        = $ctx
            Bat        = $bat
            SemAcesso  = $semAcesso
            Uptime     = '{0}h{1:00}m' -f [int] $up.TotalHours, $up.Minutes
            Start      = $p.CreationDate
            Since      = $p.CreationDate.ToString('dd/MM HH:mm')
        }

        # Ultimo recurso para saber qual config subiu: o cabecalho que o
        # start-last-history.bat grava na primeira linha do log.
        if (-not $obj.Bat) {
            $lg = Get-LogForServer $obj
            if ($lg) {
                $h = @(Get-Content -Path $lg.FullName -TotalCount 1 -ErrorAction SilentlyContinue)
                if ($h.Count -and $h[0] -match '^=== config: (.+) ===$') { $obj.Bat = $Matches[1].Trim() }
            }
        }

        # Com a config identificada, da para recuperar alias e ctx lendo o
        # proprio .bat - mesmo sem ter conseguido ler o processo.
        if ($obj.Bat -and ($obj.Alias -eq '?' -or $obj.Ctx -eq '?')) {
            $cfg = Join-Path $HistDir $obj.Bat
            if (Test-Path $cfg) {
                $txt = Get-Content -Path $cfg -Raw
                if ($obj.Alias -eq '?' -and $txt -match '--alias\s+"([^"]+)"') { $obj.Alias = $Matches[1] }
                if ($obj.Ctx   -eq '?' -and $txt -match '\s-c\s+(\d+)')        { $obj.Ctx   = $Matches[1] }
            }
        }

        $out += $obj
    }

    return @($out)
}

# "Processo vivo" nao quer dizer "pronto para atender": carregar o modelo
# leva minutos, e nesse meio tempo o /health responde 503 (ou nem escuta).
function Test-ServerReady([string] $Port) {
    if ($Port -eq '?') { return 'porta desconhecida' }
    try {
        $r = Invoke-WebRequest -Uri ("http://127.0.0.1:{0}/health" -f $Port) `
                               -UseBasicParsing -TimeoutSec 3 -ErrorAction Stop
        if ($r.StatusCode -eq 200) { return 'PRONTO' }
        return ('HTTP {0}' -f $r.StatusCode)
    } catch {
        if ($_.Exception.Message -match '503') { return 'CARREGANDO o modelo' }
        return 'ainda nao responde'
    }
}

function Show-Servers($Servers) {
    foreach ($s in $Servers) {
        $estado = Test-ServerReady $s.Port
        $cor    = if ($estado -eq 'PRONTO') { 'Green' } else { 'Yellow' }

        Write-Host ("  PID {0}  {1}" -f $s.ProcessId, $s.Alias) -ForegroundColor Yellow
        Write-Host ("     porta {0} | ctx {1} | no ar ha {2} (desde {3})" -f $s.Port, $s.Ctx, $s.Uptime, $s.Since)
        Write-Host ("     estado: {0}" -f $estado) -ForegroundColor $cor
        if ($s.Bat) { Write-Host ("     config: {0}" -f $s.Bat) }

        $log = Get-LogForServer $s
        if ($log) { Write-Host ("     log   : {0}" -f $log.Name) }
        else      { Write-Host '     log   : nenhum (subiu numa janela, a saida esta la)' -ForegroundColor DarkGray }

        if ($s.SemAcesso) {
            Write-Host '     AVISO : processo mais privilegiado que esta sessao - nao da' -ForegroundColor Red
            Write-Host '             para derruba-lo daqui. Abra um PowerShell como' -ForegroundColor Red
            Write-Host '             administrador, ou reinstale a tarefa de boot com' -ForegroundColor Red
            Write-Host '             .\install-boot-last-history.ps1 (ja sem elevacao).' -ForegroundColor Red
        }

        Write-Host ''
    }
}

# Casa o processo com o log: o arquivo e criado pelo cmd poucos segundos
# antes do llama-server nascer. A janela estreita evita pegar log alheio
# quando o server foi aberto a mao, sem redirecionamento nenhum.
function Get-LogForServer($Srv) {
    if (-not (Test-Path $LogDir)) { return $null }

    return Get-ChildItem -Path $LogDir -Filter '*.log' -File -ErrorAction SilentlyContinue |
           Where-Object { $_.CreationTime -ge $Srv.Start.AddMinutes(-3) -and
                          $_.CreationTime -le $Srv.Start.AddSeconds(15) } |
           Sort-Object CreationTime -Descending | Select-Object -First 1
}

function Watch-Log([string] $Path) {
    Write-Host ''
    Write-Host ("  Acompanhando {0}" -f $Path) -ForegroundColor Cyan
    Write-Host '  Ctrl+C sai do acompanhamento - NAO derruba o server.' -ForegroundColor DarkGray
    Write-Host ''
    Get-Content -Path $Path -Tail 40 -Wait
}

function Watch-Server($Srv) {
    $log = Get-LogForServer $Srv
    if (-not $log) {
        Write-Host ''
        Write-Host ("  O PID {0} nao tem log: subiu numa janela de console" -f $Srv.ProcessId) -ForegroundColor Yellow
        Write-Host '  (qwen38.bat aberto a mao), entao a saida esta so naquela tela.' -ForegroundColor Yellow
        Write-Host '  Para ter log, derrube e suba de novo por aqui ou pela tarefa de boot.' -ForegroundColor Yellow
        return
    }
    Watch-Log $log.FullName
}

function Read-Choice([string] $Prompt, [string[]] $Valid) {
    while ($true) {
        $a = (Read-Host $Prompt).Trim()
        if ($Valid -contains $a) { return $a }
        Write-Host ('  Opcoes: {0}' -f ($Valid -join ', ')) -ForegroundColor DarkGray
    }
}

# Read-Host puro: funciona igual no console local e num pty de SSH.
function Confirm-Yes([string] $Question, [string] $Default = 'n') {
    $hint = if ($Default -eq 's') { '[S/n]' } else { '[s/N]' }
    while ($true) {
        $a = (Read-Host "$Question $hint").Trim().ToLower()
        if ($a -eq '') { return ($Default -eq 's') }
        if (@('s', 'sim', 'y', 'yes') -contains $a) { return $true }
        if (@('n', 'nao', 'no')       -contains $a) { return $false }
        Write-Host '  Responda s ou n.' -ForegroundColor DarkGray
    }
}

# Devolve quantos NAO morreram - quem chama precisa saber, senao acaba
# anunciando "nenhum server no ar" com o server vivo, ou tentando subir
# outro em cima de uma porta ocupada.
function Stop-Servers($Servers) {
    $safe   = Get-AncestorPids
    $falhas = 0

    foreach ($s in $Servers) {
        try {
            Stop-Process -Id $s.ProcessId -Force -ErrorAction Stop
            Write-Host ("  PID {0} ({1}) derrubado." -f $s.ProcessId, $s.Alias) -ForegroundColor Green
        } catch {
            $falhas++
            Write-Host ("  Falhou ao derrubar PID {0}: {1}" -f $s.ProcessId, $_.Exception.Message) -ForegroundColor Red
            if ($s.SemAcesso -or $_.Exception.Message -match 'egado|denied') {
                Write-Host '    Esse processo roda com privilegio maior que o desta sessao.' -ForegroundColor Yellow
                Write-Host '    Saidas: rodar o llm-server como administrador, ou parar a' -ForegroundColor Yellow
                Write-Host '    tarefa de boot com: schtasks /end /tn "llama-server no boot"' -ForegroundColor Yellow
            }
            continue
        }

        # Sobra o cmd.exe do .bat, parado no "pause". Limpa junto.
        if ($s.ParentName -eq 'cmd.exe' -and $safe -notcontains $s.ParentId) {
            try {
                Stop-Process -Id $s.ParentId -Force -ErrorAction Stop
                Write-Host ("  janela cmd.exe {0} fechada junto." -f $s.ParentId) -ForegroundColor DarkGray
            } catch {
                # Ja pode ter morrido sozinho - nao e problema.
            }
        }
    }

    # Da um instante para a porta ser liberada antes de subir outro.
    Start-Sleep -Seconds 2

    return $falhas
}

# Quando o server sobe pelo start-last-history.bat, o cmd.exe pai mostra o
# launcher, nao a config. Aqui achamos no history o .bat que casa com o
# alias e o ctx do processo - o mais novo que bater ganha.
function Resolve-ConfigFromHistory([string] $Alias, [string] $Ctx) {
    if (-not (Test-Path $HistDir) -or $Alias -eq '?') { return '' }

    $cands = Get-ChildItem -Path $HistDir -Filter '*.bat' -File -ErrorAction SilentlyContinue |
             Sort-Object Name -Descending

    foreach ($f in $cands) {
        $txt = Get-Content -Path $f.FullName -Raw -ErrorAction SilentlyContinue
        if ($txt -match [regex]::Escape("--alias `"$Alias`"") -and
            ($Ctx -eq '?' -or $txt -match "\s-c\s+$Ctx\s")) {
            return $f.Name
        }
    }
    return ''
}

# Le a linha ":: Qwen... | ctx ... " que o qwen38.bat grava no history.
function Get-BatResumo([string] $Path) {
    foreach ($l in (Get-Content -Path $Path -TotalCount 5)) {
        if ($l -match '^::\s+(.+\|.+)$') { return $Matches[1].Trim() }
    }
    return ''
}

function Start-Detached([string] $Bat) {
    if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir | Out-Null }

    $log = Join-Path $LogDir ('llama-server_{0}.log' -f (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'))

    # Janela escondida + saida no log: o server nao fica preso ao terminal
    # do SSH. O "< NUL" e para o "pause" do fim do .bat nao travar a janela
    # escondida para sempre quando o server cair.
    $cmdArgs = '/c ""{0}" < NUL > "{1}" 2>&1"' -f $Bat, $log

    $p = Start-Process -FilePath "$env:SystemRoot\system32\cmd.exe" `
                       -ArgumentList $cmdArgs `
                       -WorkingDirectory $ProjectDir `
                       -WindowStyle Hidden -PassThru

    Write-Host ''
    Write-Host ("  Subindo {0}" -f (Split-Path $Bat -Leaf)) -ForegroundColor Green
    Write-Host ("  log: {0}" -f $log)

    # Confere se nao morreu de cara (caminho de modelo errado, porta em uso).
    Start-Sleep -Seconds 3
    if ($p.HasExited) {
        Write-Host ''
        Write-Host '  ATENCAO: o cmd ja saiu. Ultimas linhas do log:' -ForegroundColor Red
        if (Test-Path $log) { Get-Content $log -Tail 15 | ForEach-Object { Write-Host "    $_" } }
        return
    }

    # O modelo leva minutos carregando e a janela e escondida - sem isso
    # voce ficaria no escuro justamente na hora em que da erro.
    Write-Host ''
    if (Confirm-Yes 'Acompanhar a subida agora?' 's') {
        Watch-Log $log
    } else {
        Write-Host ("  Depois: llm-server -> opcao 3, ou Get-Content -Wait '{0}'" -f $log) -ForegroundColor DarkGray
    }
}

function Invoke-MenuStart {
    Write-Title 'Subir server'

    if (Confirm-Yes 'Server novo (configurar no qwen38.bat)?') {
        if (-not (Test-Path $MainBat)) {
            Write-Host "ERRO: nao encontrei $MainBat" -ForegroundColor Red
            return
        }
        Write-Host ''
        Write-Host '  O qwen38.bat vai rodar AQUI, nesta sessao - ele e interativo.' -ForegroundColor Yellow
        Write-Host '  No fim ele mesmo sobe o server, preso a este terminal.' -ForegroundColor Yellow
        Write-Host '  Por SSH: gere a config, derrube com Ctrl+C e rode llm-server de' -ForegroundColor Yellow
        Write-Host '  novo escolhendo-a no historico - ai ela sobe solta do terminal.' -ForegroundColor Yellow
        Write-Host ''
        & "$env:SystemRoot\system32\cmd.exe" /c "`"$MainBat`""
        return
    }

    if (-not (Test-Path $HistDir)) {
        Write-Host "ERRO: nao encontrei $HistDir" -ForegroundColor Red
        return
    }

    # Nomes sao qwen38_yyyy-MM-dd_HH-mm.bat, ordenaveis: decrescente = novos.
    $hist = @(Get-ChildItem -Path $HistDir -Filter '*.bat' -File |
              Sort-Object Name -Descending | Select-Object -First 3)

    if ($hist.Count -eq 0) {
        Write-Host ''
        Write-Host "  Nada em $HistDir - use a opcao de server novo." -ForegroundColor Yellow
        return
    }

    Write-Host ''
    Write-Host '  Ultimas configs:' -ForegroundColor Cyan
    Write-Host ''
    for ($i = 0; $i -lt $hist.Count; $i++) {
        Write-Host ("  [{0}] {1}" -f ($i + 1), $hist[$i].Name) -ForegroundColor Yellow
        $r = Get-BatResumo $hist[$i].FullName
        if ($r) { Write-Host ("      {0}" -f $r) }
    }
    Write-Host '  [0] cancelar'
    Write-Host ''

    while ($true) {
        $a = (Read-Host ("Escolha [0-{0}]" -f $hist.Count)).Trim()
        if ($a -eq '0') { Write-Host '  Cancelado - nenhum server subiu.'; return }
        if ($a -match '^\d+$' -and [int] $a -ge 1 -and [int] $a -le $hist.Count) {
            Start-Detached $hist[[int] $a - 1].FullName
            return
        }
        Write-Host ("  Digite um numero de 0 a {0}." -f $hist.Count) -ForegroundColor DarkGray
    }
}

# ------------------------------------------------------------------
#  Fluxo
# ------------------------------------------------------------------

Write-Title 'llm-server'

# O @() e obrigatorio: return de funcao desembrulha array de 1 item.
$servers = @(Get-LlamaServers)

if ($servers.Count -eq 0) {
    Write-Host '  Nenhum llama-server rodando.' -ForegroundColor DarkGray
    Invoke-MenuStart
    Write-Host ''
    exit 0
}

Write-Host ("  {0} llama-server rodando:" -f $servers.Count) -ForegroundColor Green
Write-Host ''
Show-Servers $servers

Write-Host '  [1] Fechar' -ForegroundColor Yellow
Write-Host '  [2] Rodar novo   (fecha o que esta no ar antes)' -ForegroundColor Yellow
Write-Host '  [3] Ver o server em tempo real' -ForegroundColor Yellow
Write-Host '  [0] Sair sem mexer em nada'
Write-Host ''

switch (Read-Choice 'Escolha [0-3]' @('0', '1', '2', '3')) {

    '1' {
        Write-Host ''
        $falhas = Stop-Servers $servers
        if ($falhas -eq 0) {
            Write-Host '  Nenhum server no ar agora.' -ForegroundColor DarkGray
        } else {
            Write-Host ("  {0} server(s) CONTINUAM no ar - veja o motivo acima." -f $falhas) -ForegroundColor Red
        }
    }

    '2' {
        Write-Host ''
        $falhas = Stop-Servers $servers
        if ($falhas -gt 0) {
            # Subir outro agora so daria conflito de porta e de VRAM.
            Write-Host ("  {0} server(s) CONTINUAM no ar - nao vou subir outro por cima." -f $falhas) -ForegroundColor Red
        } else {
            Invoke-MenuStart
        }
    }

    '3' {
        $alvo = $servers[0]

        # So pergunta qual quando ha ambiguidade de verdade.
        if ($servers.Count -gt 1) {
            $pids = @($servers | ForEach-Object { [string] $_.ProcessId })
            $alvo = $servers | Where-Object {
                [string] $_.ProcessId -eq (Read-Choice ('Qual PID? [{0}]' -f ($pids -join '/')) $pids)
            } | Select-Object -First 1
        }

        Watch-Server $alvo
    }

    '0' {
        Write-Host ''
        Write-Host '  Nada foi alterado.' -ForegroundColor DarkGray
    }
}

Write-Host ''
