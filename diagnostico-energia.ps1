# Logger continuo de energia das GPUs.
# Grava linha a linha em CSV, com flush imediato, para sobreviver a corte de energia.

$saida = "D:\llm\logs-energia"
if (-not (Test-Path $saida)) { New-Item -ItemType Directory -Path $saida | Out-Null }

$arquivo = Join-Path $saida ("energia-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".csv")
$campos  = "power.draw,temperature.gpu,utilization.gpu,clocks.sm,clocks.mem,clocks_throttle_reasons.active"

"hora,gpu0_W,gpu0_C,gpu0_util,gpu0_sm,gpu0_mem,gpu0_throttle,gpu1_W,gpu1_C,gpu1_util,gpu1_sm,gpu1_mem,gpu1_throttle" |
    Out-File -FilePath $arquivo -Encoding utf8

Write-Host "Gravando em: $arquivo"
Write-Host "Limites atuais:"
nvidia-smi --query-gpu=index,power.limit --format=csv,noheader
Write-Host "`nCtrl+C para parar.`n"

while ($true) {
    $l = nvidia-smi --query-gpu=$campos --format=csv,noheader,nounits
    if ($l.Count -ge 2) {
        $linha = (Get-Date -Format "HH:mm:ss.fff") + "," + ($l[0] -replace '\s*,\s*', ',') + "," + ($l[1] -replace '\s*,\s*', ',')
        Add-Content -Path $arquivo -Value $linha -Encoding utf8
    }
    Start-Sleep -Milliseconds 500
}
