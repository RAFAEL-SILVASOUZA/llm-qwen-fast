#!/usr/bin/env bash
# =====================================================================
#  Qwen3.8-27B - llama-server (v4) - porta Linux/WSL do qwen38.bat
#
#  Uso:  bash /mnt/d/llm/qwen38.sh
#
#  DIFERENCAS EM RELACAO AO .bat (nao sao escolhas de estilo):
#
#  1. "Ambas as GPUs" faz `unset CUDA_VISIBLE_DEVICES`, nao
#     CUDA_VISIBLE_DEVICES="". No Windows, `set "VAR="` APAGA a variavel;
#     em bash, exportar string vazia deixa a variavel definida e vazia,
#     e o CUDA interpreta isso como "nenhum dispositivo visivel". Seria
#     um build 100% CPU silencioso.
#
#  2. O carimbo de tempo do history vem de `date`, nao do PowerShell.
#     O .bat chamava o PowerShell so porque %DATE%/%TIME% dependem do
#     locale do Windows.
#
#  3. A linha de comando vive num array (ARGS), nao numa string. O
#     history e gerado do MESMO array via `printf %q`, entao continua
#     valendo a garantia do .bat: o que sobe aqui e o que fica salvo.
#
#  4. Os indices de GPU sao verificados contra a enumeracao do proprio
#     llama-server (veja GPU_TI/GPU_NONTI abaixo). A ordem do CUDA nao e
#     obrigatoriamente a do nvidia-smi, que sempre ordena por PCI.
#
#  5. MEDIDO: o Windows nativo e 6 a 8% mais rapido que este script no
#     WSL2, com aceite de draft igualado (0,474 vs 0,484 -> 32,74 vs
#     30,98 tok/s). A diferenca e real mas pequena; nao vale trocar de
#     ambiente por ela sozinha.
# =====================================================================

set -uo pipefail

BASE="/mnt/d/models/unsloth/Qwen3.8-27B-GGUF"
LLAMA_SERVER="$HOME/llama.cpp/build/bin/llama-server"

# Template de chat alternativo, oferecido no menu TEMPLATE DE CHAT.
# Caminho absoluto de proposito: o arquivo salvo em history/ roda de
# outra pasta e um caminho relativo nao acharia o .jinja de la.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TPLFILE="$SCRIPT_DIR/templates/qwen3.8-claude-code.jinja"

# ---------------------------------------------------------------------
#  TETO DE PENSAMENTO - --reasoning-budget
#
#  O reasoning_effort do template e so um empurrao dentro do prompt.
#  Medido nesta maquina: com xhigh o modelo gastou 25.043 caracteres
#  pensando e NAO chegou a responder. Nenhum valor de esforco impoe
#  limite de tokens; o template nao tem como impor.
#
#  O --reasoning-budget e o limite duro: ao atingir N tokens de
#  pensamento o proprio servidor fecha a tag e obriga o modelo a
#  responder. Vale por request - nao e um total da conversa.
#
#  Nao reduz a inteligencia abaixo do teto: o que corta e a cauda em
#  que o modelo ja estava girando em falso. 8192 e cerca de 4x o
#  pensamento tipico de uma tarefa dificil no low e ainda bem abaixo
#  do estouro do xhigh.
#
#  0 desliga o pensamento, -1 volta ao ilimitado - o default do build.
#
#  A MENSAGEM - --reasoning-budget-message
#
#  Nao e uma instrucao entregue ao modelo. O sampler FORCA esses
#  tokens um a um dentro do proprio pensamento dele, com todos os
#  outros logits em -inf, e emenda a tag de fechamento em seguida
#  (common/common.h:291 e common/reasoning-budget.h:25). O modelo
#  "escreve" aquilo sem escolher e continua a partir dali.
#
#  Por isso ela e em primeira pessoa: o que faz a mensagem servir
#  nao e o significado, e fazer a transicao para a tag parecer
#  natural na sequencia de tokens. Um "Conclua agora" no imperativo
#  seria um corpo estranho no meio de um monologo.
#
#  Comeca com ponto-espaco de proposito: o corte cai no meio de uma
#  frase qualquer, e o ponto fecha o fragmento truncado.
#
#  Uma linha so. Este argumento NAO passa por string_process_escapes
#  (common/arg.cpp:864 trata apenas prompt, prefix, suffix,
#  antiprompt e seq_breakers), entao um \n iria literalmente como
#  barra-n para dentro do pensamento.
#
#  Em ingles porque o modelo pensa em ingles em tarefa tecnica, e
#  trocar de idioma no ultimo token do pensamento e a forma mais
#  provavel de fazer a resposta sair no idioma errado. O idioma da
#  resposta continua vindo do prompt do usuario.
# ---------------------------------------------------------------------
THINKBUDGET=8192
THINKMSG=". Considering the limited time, I have to stop thinking here and answer with what I have so far, stating clearly anything that is still uncertain."

# ---------------------------------------------------------------------
#  Indices CUDA das duas placas.
#
#  MEDIDO em 2026-08-17 com
#    ~/llama.cpp/build/bin/llama-server --list-devices
#      CUDA0: NVIDIA GeForce RTX 3090 Ti (24563 MiB)
#      CUDA1: NVIDIA GeForce RTX 3090    (24575 MiB)
#
#  NAO use o nvidia-smi para isso. Ele ordena SEMPRE por barramento PCI e
#  nesta maquina da o inverso:
#      0 = 3090     (bus 01:00.0)
#      1 = 3090 Ti  (bus 04:00.0)
#  O que CUDA_VISIBLE_DEVICES e -ts usam e a ordem do CUDA acima, nao a
#  do nvidia-smi. Se trocar de placa ou de driver, rode --list-devices de
#  novo e ajuste aqui; o script confere os nomes no arranque.
# ---------------------------------------------------------------------
GPU_TI=0        # RTX 3090 Ti  (24.563 MiB)
GPU_NONTI=1     # RTX 3090     (24.575 MiB)

# =====================================================================
#  BLOCO A - MEDIDO COM 1 AGENTE, PROMPT DE 59.619 TOKENS, ctx 65536
#  (UD-Q4_K_XL, 3090 Ti + 3090, Windows, build b10356)
#
#  ATENCAO: TODO o bloco A foi medido com --temp 1. Veja o bloco C -
#  a temperatura muda o ranking do MTP por completo.
#
#    1 GPU  ub1024 mtp-n2    1066 tok/s prefill   39,3 tok/s geracao  (aceite 53%)
#    1 GPU  ub1024 mtp-n4    1068                 36,8               (aceite 33%)
#    1 GPU  ub1024 mtp-off   1159                 36,8
#    1 GPU  ub512  mtp-n4    1010                 37,5
#    1 GPU  ub2048 mtp-n4    1074                 32,1  <- ub alto derruba geracao
#    1 GPU  ub1024 kv-q8     1059                 34,6  <- q8 custa ~6%
#    2 GPUs ub1024 mtp-n4     675                 23,3  <- 37% MAIS LENTO
#
#  O que cabe em 1 GPU (24.564 MiB), UD-Q4_K_XL:
#    ctx    KV     MTP  mmproj  resultado   VRAM usada
#     64k   f16    n2   sim     OK          23.696 MiB
#     96k   q8_0   n2   sim     OK          23.422 MiB
#    131k   q8_0   n2   NAO     OK          23.767 MiB
#    131k   q8_0   off  sim     OK          23.404 MiB
#    131k   q8_0   n2   sim     CRASH
#    131k   f16    off  NAO     CRASH
#    262k   qualquer coisa      so com 2 GPUs
#
#  A PEGADINHA: o MTP cria um SEGUNDO contexto com o mesmo n_ctx
#  (common/speculative.cpp:2364 -> llama_init_from_model com os mesmos
#  cparams). Ou seja, ligar MTP DOBRA o custo de KV. Ele herda o q8_0
#  do cache principal, mas continua sendo um KV inteiro a mais.
#  Em 131k voce escolhe: ou MTP, ou mmproj. Nao cabem os dois.
#  Confirmacao no log: aparecem DUAS linhas "rounding down to N" quando
#  o MTP esta ligado, uma para cada contexto.
# =====================================================================
#  BLOCO B - PROMPTS CURTOS (~500 tokens), temp 1, efeitos isolados
#
#  A VARIAVEL QUE DOMINA TUDO E O ACEITE DE DRAFT. Ele oscilou de 0,47 a
#  0,98 entre rodadas, movendo a geracao de 31 para 74 tok/s. Isso e
#  maior que sistema operacional, quantizacao e topologia somados.
#  SO COMPARE MEDICOES COM ACEITE PARECIDO. O numero sai em toda linha
#  "draft acceptance" do log.
#
#  Comparacoes validas (aceite 0,47-0,53), 1 agente:
#    WSL2    Q6_K  2 GPUs  aceite 0,484   30,98 tok/s
#    Windows Q6_K  2 GPUs  aceite 0,474   32,74
#    Windows Q4    2 GPUs  aceite 0,487   35,39
#    Windows Q4    1 GPU   aceite 0,527   44,41
#
#  Efeitos isolados:
#    Windows nativo vs WSL2 ......... +6 a 8%
#    Q4 vs Q6_K ..................... +7%
#    1 GPU vs 2 GPUs ................ +20% (prompt curto) / +37% (59k)
#
#  Com 2 AGENTES simultaneos (2 GPUs, Q4, temp 1): ~25 tok/s cada,
#  ~50 agregado. A queda pela metade NAO tem conserto por flags: o custo
#  por forward pass e dominado por overhead fixo, e overhead fixo e
#  justamente o que o batching nao amortiza.
#
#  NAO tiveram efeito mensuravel (dentro do ruido de 5%):
#    -t 8 vs -t 4  /  -b 512 vs -b 2048  /  mtp n2 vs n3 com 2 agentes
#
#  --backend-sampling FOI REMOVIDO deste script. Com grammar (tool
#  calling / saida estruturada, que todo agente usa) o llama.cpp o
#  desliga sozinho em toda requisicao:
#    W common_sampler_init: backend sampling is not compatible with
#      grammar, disabling
#  Era um no-op. Se o seu cliente NAO usar grammar, vale re-testar.
#
#  NAO FUNCIONA nesta build:
#    -sm row  ->  "device CUDA0 does not support split buffers"
#                 (gate introduzido pelo commit 74976e1, build ~b9890)
# =====================================================================
#  BLOCO C - CARGA REAL DE AGENTE. AS DUAS MAIORES DESCOBERTAS.
#
#  1) TEMPERATURA 0.3 em vez de 1.0  ->  +55%
#       Q6_K  temp 1.0 -> 32,74 tok/s   |  temp 0.3 -> 50,70
#       Q4    temp 1.0 -> 35,39         |  temp 0.3 -> 55,04
#     Dois modelos, mesma magnitude. O aceite sobe pouco (0,47 -> 0,54);
#     o ganho esta no TEMPO POR PASSO, que cai de ~72 para ~49 ms.
#     Hipotese: com amostragem estocastica larga o caminho de verificacao
#     do MTP fica caro; com temp baixa a distribuicao colapsa e ele fica
#     trivial. Nao confirmado, mas o efeito e reproduzivel.
#
#  2) n-max 4 em vez de 3, com carga real  ->  +11%
#     Trabalho de agente e MUITO mais previsivel que teste sintetico:
#     aceite de 0,78 a 0,98 em vez de 0,47-0,55.
#       n-max 3: mean len 3,3-3,96 (teto 4,0) -> 55-65 tok/s  <- SATURADO
#       n-max 4: mean len 4,30-4,58 (teto 5,0) -> 60-74 tok/s
#     Como o n4 ainda nao encosta no teto, o n-max 5 provavelmente ainda
#     rende (~5-8%). O 6 trava esta build.
#
#  COMO LER: compare mean len, nao tok/s. Se o mean len encostar no teto
#  (n-max + 1), suba o n-max. Se ficar bem abaixo, o limitante e o aceite
#  e subir o n-max so custa tempo por passo.
#
#  DEGRADACAO POR CONTEXTO (Q6_K, n3, temp 0.3, carga real, 2 GPUs):
#    10k -> 55,6 ms/passo (~69 tok/s)     75k -> 72,0 (~47)
#    25k -> 56,6          (~68)           93k -> 78,3 (~49)
#    50k -> 67,2          (~54)          118k -> 87,1 (~40)
#  Ajuste: ~53 ms fixos + 0,29 ms por 1000 tokens de contexto.
#  Extrapolando: ~30 tok/s aos 200k, ~25 aos 262k.
#  Se as sessoes passam de 100k, reiniciar o contexto rende mais que
#  qualquer flag.
# =====================================================================

# ---------------------------------------------------------------------
#  Helpers de menu: equivalente ao `choice /c <chars> /n /m <prompt>`
#  do cmd. Le UM caractere, sem echo de linha, e so aceita os validos.
# ---------------------------------------------------------------------
CHOICE=""
ask() {
  local prompt="$1" valid="$2" c
  while :; do
    printf '%s' "$prompt"
    IFS= read -r -n1 c
    printf '\n'
    if [[ -n "$c" && "$valid" == *"$c"* ]]; then
      CHOICE="$c"
      return 0
    fi
  done
}

title() { printf '\033]0;%s\007' "$1"; }

title "Qwen3.8-27B - llama-server (v4)"

# ---------------------------------------------------------------------
#  Confere a enumeracao das GPUs antes de qualquer coisa.
# ---------------------------------------------------------------------
if [[ ! -x "$LLAMA_SERVER" ]]; then
  echo "[ERRO] llama-server nao encontrado em:"
  echo "  $LLAMA_SERVER"
  echo
  echo "Compile primeiro (veja o README ao lado deste script)."
  exit 1
fi

DEVLIST="$($LLAMA_SERVER --list-devices 2>&1)"
if ! grep -q '3090 Ti' <<<"$DEVLIST"; then
  echo "[AVISO] Nao reconheci uma 3090 Ti na lista de dispositivos:"
  echo "$DEVLIST"
  echo
  echo "Os indices GPU_TI/GPU_NONTI no topo deste script podem estar errados."
  read -r -p "Continuar assim? [s/N]: " _c
  [[ "$_c" == [sS] ]] || exit 1
fi

# =====================================================================
#  MENUS
# =====================================================================

menu_quant() {
  clear
  cat <<'EOF'
===============================
  MODELO
===============================
  [1] UD-Q4_K_XL   ~17 GB   (unico que roda bem em 1 GPU, e 7% mais rapido)
  [2] Q6_K         ~21 GB   (exige 2 GPUs na pratica)
  [3] Q8_0         ~27 GB   (exige 2 GPUs)

EOF
  ask "Escolha [1-3]: " "123"
  case "$CHOICE" in
    1) QUANT="Qwen3.8-27B-UD-Q4_K_XL"; QID="q4" ;;
    2) QUANT="Qwen3.8-27B-Q6_K";       QID="q6" ;;
    3) QUANT="Qwen3.8-27B-Q8_0";       QID="q8" ;;
  esac
}

menu_vis() {
  clear
  echo "Modelo: $QUANT"
  echo
  cat <<'EOF'
===============================
  VISAO (mmproj)
===============================
  [1] Nao carregar  - libera ~1,5 GB, permite 131k em 1 GPU
  [2] Carregar      - necessario para imagens

  Alem da VRAM, carregar o mmproj desliga o reaproveitamento de
  cache por deslocamento (server-context.cpp:3227 poe
  can_cache_reuse = false quando ha mtmd).

EOF
  ask "Escolha [1-2]: " "12"
  case "$CHOICE" in
    1) VIS=0; VISNAME="sem-visao" ;;
    2) VIS=1; VISNAME="com-visao" ;;
  esac
}

menu_agentes() {
  clear
  echo "Modelo: $QUANT   $VISNAME"
  echo
  cat <<'EOF'
===============================
  AGENTES SIMULTANEOS
===============================
  [1] 1 agente   - toda a velocidade e todo o contexto para um so
  [2] 2 agentes  - contexto DIVIDIDO por 2, velocidade por agente
                   cai para cerca de metade

  -c e o orcamento TOTAL de KV, nao por slot. Com 2 agentes e
  -c 262144, cada um recebe 131072. Para 262144 em CADA seriam
  necessarios -c 524288, que nao cabe nem com as duas placas.

  Medido: 2 agentes = ~25 tok/s cada, ~50 agregado (temp 1).
          1 agente  = ~35 a 74 tok/s conforme temp e aceite.
  O agregado quase nao sobe com 2 agentes. Se os dois nao forem
  usados de verdade ao mesmo tempo, fique com 1.

EOF
  ask "Escolha [1-2]: " "12"
  case "$CHOICE" in
    1) NP=1; BATCHARGS=(-ub 1024) ;;
    2) NP=2; BATCHARGS=(-b 512 -ub 512) ;;
  esac
}

menu_ctx() {
  clear
  echo "Modelo: $QUANT   $VISNAME   Agentes: $NP"
  echo
  cat <<'EOF'
===============================
  CONTEXTO (TOTAL, dividido entre os agentes)
===============================
  [1]  64K   (65536)
  [2]  96K   (98304)
  [3] 131K  (131072)
  [4] 262K  (262144)  - nativo, exige 2 GPUs
  [5] 400K  (400000)  - so faz sentido com 2 agentes (200k cada)
  [6] Digitar manualmente

EOF
  [[ "$NP" == "2" ]] && echo "  Lembre: com 2 agentes cada um fica com METADE do valor acima." && echo
  ask "Escolha [1-6]: " "123456"
  CTXMANUAL=0
  case "$CHOICE" in
    1) CTX=65536;  CID="64"  ;;
    2) CTX=98304;  CID="96"  ;;
    3) CTX=131072; CID="131" ;;
    4) CTX=262144; CID="262" ;;
    5) CTX=400000; CID="390" ;;
    6) menu_ctx_manual ;;
  esac
}

# ---------------------------------------------------------------------
#  Le um n_ctx arbitrario. Volta a pedir enquanto a entrada nao servir;
#  o unico caso que e' aviso-com-escolha, e nao recusa, e' passar do
#  contexto nativo do modelo.
# ---------------------------------------------------------------------
menu_ctx_manual() {
  local v
  while :; do
    printf '\n'
    read -r -p "Tokens de contexto TOTAL (ex: 80000): " v

    if [[ ! "$v" =~ ^[0-9]+$ ]]; then
      echo "  Valor invalido: use apenas digitos."
      continue
    fi

    # 10# forca base decimal. Sem isso um "0100" digitado seria lido como
    # octal pela aritmetica do bash e viraria 64.
    v=$((10#$v))

    # Com -np 1 o micro-batch e 1024; com -np 2 e 512 mas o contexto
    # ainda precisa sobrar para os dois slots. O piso de 2048 cobre os
    # dois casos e evita um erro confuso 80s depois, no carregamento.
    if (( v < 2048 )); then
      echo "  Minimo 2048."
      continue
    fi

    if [[ "$NP" == "2" ]]; then
      echo
      echo "  Com 2 agentes isso da cerca de $(( v / 2 )) tokens por agente."
      echo "  O servidor arredonda para baixo ate ficar divisivel por"
      echo "  n_seq_max - confira a linha n_ctx_slot no log."
    fi

    if (( v > 262144 )); then
      echo
      if [[ "$NP" == "1" ]]; then
        echo "  $v passa do contexto nativo do modelo (262144)."
        echo "  Sem rope/YaRN configurado a qualidade degrada acima disso."
        ask "  Usar mesmo assim? [S/N]: " "sSnN"
        [[ "$CHOICE" == [sS] ]] || continue
      else
        echo "  Com 2 agentes o limite por slot continua sendo 262144."
        echo "  Um total acima de 524288 seria desperdicio."
      fi
    fi

    CTX=$v
    # Rotulo para o titulo e o nome do arquivo de history. Os CID dos
    # presets misturam /1024 (64, 96) com /1000 (131, 262); aqui uso
    # /1024 sempre. Efeito: digitar 131072 rotula 128k, nao 131k.
    CID=$(( v / 1024 ))
    CTXMANUAL=1
    return
  done
}

menu_kv() {
  clear
  echo "Modelo: $QUANT   $VISNAME   Agentes: $NP   Contexto: $CTX"
  echo
  cat <<'EOF'
===============================
  CACHE KV
===============================
  [1] Q8_0   - metade da VRAM, custa ~6% de geracao
  [2] F16    - geracao mais rapida, so cabe ate 64k

  Perder 6% com q8_0 e muito melhor do que perder 20 a 37%
  caindo para o split de 2 GPUs.

EOF
  ask "Escolha [1-2]: " "12"
  case "$CHOICE" in
    1) KVARGS=(--cache-type-k q8_0 --cache-type-v q8_0); KVNAME="q8_0"; KID="q8"  ;;
    2) KVARGS=();                                        KVNAME="f16";  KID="f16" ;;
  esac
}

menu_temp() {
  clear
  echo "Modelo: $QUANT   Agentes: $NP   Contexto: $CTX   KV: $KVNAME"
  echo
  cat <<'EOF'
===============================
  TEMPERATURA
===============================
  [1] 0.3   - MELHOR MEDIDO: +55% de geracao. Recomendado para agentes.
  [2] 0.6   - meio-termo, NAO MEDIDO
  [3] 1.0   - recomendacao oficial do Qwen (com top-p 0,95 / top-k 20)

  MEDIDO (1 agente, 2 GPUs, Windows):
    Q6_K  temp 1.0 -> 32,74 tok/s  |  temp 0.3 -> 50,70   (+55%)
    Q4    temp 1.0 -> 35,39        |  temp 0.3 -> 55,04   (+56%)

  Este e o maior ganho isolado da maquina - maior que sistema
  operacional, quantizacao e numero de GPUs somados.

  O aceite de draft sobe pouco (0,47 -> 0,54); o ganho vem do tempo
  por passo, que cai de ~72 para ~49 ms. A explicacao provavel e o
  custo do caminho de verificacao do MTP com amostragem estocastica
  larga. Sem MTP o efeito deve ser bem menor - nao medido.

  Custo: menos diversidade na saida. Para agentes que executam
  tarefas isso costuma ser neutro ou ate positivo. Para escrita
  criativa, prefira 1.0.

EOF
  ask "Escolha [1-3]: " "123"
  case "$CHOICE" in
    1) TEMPV="0.3"; TID="t03" ;;
    2) TEMPV="0.6"; TID="t06" ;;
    3) TEMPV="1";   TID="t10" ;;
  esac
}

menu_mtp() {
  clear
  echo "Modelo: $QUANT   Agentes: $NP   Contexto: $CTX   KV: $KVNAME   Temp: $TEMPV"
  echo
  cat <<'EOF'
===============================
  MTP (decodificacao especulativa)
===============================
  [1] n-max 4  - MELHOR MEDIDO com carga real: mean len 4,3-4,58, 60-74 tok/s
  [2] n-max 5  - NAO MEDIDO: o n4 ainda nao encosta no teto, deve render
  [3] n-max 3  - mean len 3,3-3,96 (teto 4,0) - SATURADO, 55-65 tok/s
  [4] n-max 2  - melhor com temp 1 e aceite baixo (39,3 tok/s la)
  [5] Desligado - economiza um KV inteiro de VRAM

  COMO ESCOLHER: o teto do mean len e (n-max + 1). Se o mean len que
  aparece no log encostar no teto, suba o n-max. Se ficar bem abaixo,
  o limitante e o aceite e subir o n-max so custa tempo por passo.

  n-max e TEMPERATURA se sintonizam JUNTOS:
    temp 1.0 -> aceite 0,33-0,53 -> n2 ganha (o bloco A mediu isso)
    temp 0.3 -> aceite 0,78-0,98 -> n4 ganha (carga real de agente)
  As duas medicoes estao certas; a conclusao e que nao da para
  escolher o n-max sem fixar a temperatura antes.

  n-max 6 trava esta build - nao usar.
  O custo de VRAM do MTP e o MESMO em qualquer n-max: o segundo
  contexto e criado com o n_ctx inteiro. Se faltar VRAM, desligue.

EOF
  ask "Escolha [1-5]: " "12345"
  case "$CHOICE" in
    1) MTPARGS=(--spec-type draft-mtp --spec-draft-n-max 4); MTPNAME="n4";  MID=1 ;;
    2) MTPARGS=(--spec-type draft-mtp --spec-draft-n-max 5); MTPNAME="n5";  MID=1 ;;
    3) MTPARGS=(--spec-type draft-mtp --spec-draft-n-max 3); MTPNAME="n3";  MID=1 ;;
    4) MTPARGS=(--spec-type draft-mtp --spec-draft-n-max 2); MTPNAME="n2";  MID=1 ;;
    5) MTPARGS=();                                           MTPNAME="off"; MID=0 ;;
  esac
}

menu_effort() {
  clear
  echo "Modelo: $QUANT   Contexto: $CTX   KV: $KVNAME   MTP: $MTPNAME   Temp: $TEMPV"
  echo
  cat <<'EOF'
===============================
  ESFORCO DE RACIOCINIO (padrao)
===============================
  [1] medium  - NAO e um meio-termo: neste valor o template do
                modelo nao injeta instrucao nenhuma (string vazia)
  [2] low     - unico que pede brevidade de fato
  [3] xhigh   - NAO recomende como padrao: no teste gastou
                16.000 tokens pensando e nao chegou a responder

  A escala real e: low (freia) / medium (silencio) / xhigh (acelera).
  "high" o template remapeia silenciosamente para xhigh, e a ausencia
  do parametro tambem cai em xhigh.

  Medido nesta maquina (caracteres de pensamento):
    tarefa facil:   low 1.454   medium 1.639   xhigh 1.517  (ruido)
    tarefa dificil: low 3.171 e respondeu; xhigh 25.043 e nao respondeu
  Em tarefa curta o ajuste nao aparece; em tarefa aberta vale 8x.
  E um empurrao, nao um teto: o template nao impoe limite de tokens.
  Quem impoe o teto e o --reasoning-budget da linha de comando: ao
  chegar nesse numero de tokens de pensamento o servidor fecha a tag
  sozinho e o modelo tem de responder. Por isso o xhigh aqui nao
  trava mais - ele acelera ate o teto e para.

  O cliente sobrescreve por request com:
    "chat_template_kwargs": {"reasoning_effort": "xhigh"}
  Tem de ser DENTRO de chat_template_kwargs. Um "reasoning_effort"
  no topo do JSON (estilo OpenAI) este servidor ignora.

EOF
  ask "Escolha [1-3]: " "123"
  case "$CHOICE" in
    1) EFFORT="medium" ;;
    2) EFFORT="low"    ;;
    3) EFFORT="xhigh"  ;;
  esac
}

menu_gpu() {
  clear
  echo "Modelo: $QUANT   Contexto: $CTX   KV: $KVNAME   MTP: $MTPNAME   Temp: $TEMPV   Esforco: $EFFORT"
  echo
  cat <<EOF
===============================
  GPUs
===============================
  [1] Somente a 3090 Ti (indice CUDA $GPU_TI)  - RECOMENDADO se couber
  [2] Somente a 3090    (indice CUDA $GPU_NONTI)
  [3] Ambas (split por camada) - so quando NAO couber em uma

  Medido, prompt 59k: 2 GPUs = 675 tok/s prefill e 23,3 de geracao,
  contra 1066 / 39,3 em uma so - 37% mais lento.
  Medido, prompt curto e aceite igualado: 20% mais lento.
  Em qualquer dos dois casos o split soma VRAM, nao velocidade.

  -sm row nao funciona nesta build ("does not support split buffers"),
  entao o split por camada e a unica opcao com 2 GPUs.

  ALTERNATIVA A 2 AGENTES: em vez de um servidor com -np 2 nas duas
  placas, abra DOIS terminais e rode este script duas vezes, escolhendo
  [1] num e [2] no outro, com portas diferentes (edite PORT abaixo).
  Cada agente fica com uma GPU inteira: ~44 tok/s em vez de ~25.
  Custa contexto - cabe ~96k a 131k por placa com Q4 + KV q8_0.

EOF
  ask "Escolha [1-3]: " "123"

  GPUARGS=()
  MULTI=0
  case "$CHOICE" in
    1) export CUDA_VISIBLE_DEVICES="$GPU_TI" ;;
    2) export CUDA_VISIBLE_DEVICES="$GPU_NONTI" ;;
    3)
      # unset, NAO ="" - ver nota 1 no cabecalho.
      unset CUDA_VISIBLE_DEVICES
      # -ts da a fatia maior para a Ti. A ordem do -ts segue os indices
      # CUDA, entao a proporcao depende de qual placa e a 0.
      if [[ "$GPU_TI" -eq 0 ]]; then
        GPUARGS=(-sm layer -ts 1.1,0.9)
      else
        GPUARGS=(-sm layer -ts 1.1,0.9)
      fi
      MULTI=1
      ;;
  esac
}

menu_template() {
  clear
  echo "Modelo: $QUANT   Contexto: $CTX   KV: $KVNAME   MTP: $MTPNAME   Temp: $TEMPV   Esforco: $EFFORT"
  echo
  cat <<'EOF'
===============================
  TEMPLATE DE CHAT
===============================
  [1] do modelo    - o que vem dentro do GGUF (padrao)
  [2] Claude Code  - copia tolerante, em templates/

  Escolha [2] se o cliente for o Claude Code, ou qualquer proxy
  Anthropic -> OpenAI. O template do GGUF recusa mensagem "system"
  fora do inicio da conversa:

    500 ... raise_exception('System message must be at the beginning.')
    Retrying in 1s - attempt 4/10

  O Claude Code injeta system-reminder no MEIO da conversa a cada
  turno, entao o erro e deterministico e o retry nunca passa: a
  mensagem continua la no request seguinte. Nao ha o que ajustar no
  cliente - quem recusa e o template.

  A copia troca 4 raise_exception por fallback: system fora do inicio
  vira um turno system inline; role e bloco de conteudo desconhecidos
  nao derrubam mais o request. Fora isso e o mesmo arquivo - conversa
  que o original ja aceitava sai token a token igual (conferido),
  entao [2] nao custa nada em qualidade. Os raise de tool_call
  ficaram de proposito: ali um fallback daria chamada de ferramenta
  errada em silencio, pior que um 500.

EOF
  ask "Escolha [1-2]: " "12"

  TPLARGS=()
  case "$CHOICE" in
    1) TPLNAME="do-modelo" ;;
    2)
      if [[ ! -f "$TPLFILE" ]]; then
        clear
        echo "============================================"
        echo "  ATENCAO: template nao encontrado"
        echo "============================================"
        echo
        echo "  $TPLFILE"
        echo
        echo "  O arquivo faz parte do repositorio. Se ele sumiu, da para"
        echo "  regerar: pegue o template do GGUF com"
        echo "    curl -s http://localhost:1234/props"
        echo "  e troque os raise_exception como descrito no cabecalho dele."
        echo
        read -r -p "Enter para voltar ao menu..."
        menu_template
        return
      fi
      TPLARGS=(--chat-template-file "$TPLFILE")
      TPLNAME="claude-code"
      ;;
  esac
}

# ---------------------------------------------------------------------
#  Bloqueia combinacoes que foram medidas como impossiveis em 1 GPU.
#  Retorna 1 se o usuario desistir (o loop principal recomeca).
# ---------------------------------------------------------------------
validate() {
  local WARN="" MANUAL=0

  if [[ "${CTXMANUAL:-0}" == "1" ]]; then
    # Um valor manual nao casa com nenhum dos if de preset abaixo, entao
    # teria passado sem aviso nenhum. Vale tambem com 2 GPUs: "nao
    # medido" nao depende de quantas placas ha.
    WARN="contexto manual ($CTX) - esta combinacao nao foi medida."
    MANUAL=1
  elif [[ "$MULTI" == "1" ]]; then
    WARN=""
  elif [[ "$QID" != "q4" ]]; then
    WARN="$QUANT nao cabe em 1 GPU - use as duas."
  elif [[ "$CID" == "390" ]]; then
    WARN="400k exige as 2 GPUs."
  elif [[ "$CID" == "262" ]]; then
    WARN="262k exige as 2 GPUs."
  elif [[ "$CID" == "131" ]]; then
    if [[ "$KID" == "f16" ]]; then
      WARN="131k com KV f16 nao cabe em 1 GPU - use q8_0."
    elif [[ "$MID" == "1" && "$VIS" == "1" ]]; then
      WARN="131k + MTP + mmproj nao cabe. Desligue o MTP OU a visao."
    fi
  elif [[ "$CID" == "96" && "$KID" == "f16" ]]; then
    WARN="96k com KV f16 provavelmente nao cabe - use q8_0."
  fi

  if [[ -n "$WARN" ]]; then
    clear
    echo "============================================"
    echo "  ATENCAO: $WARN"
    echo "============================================"
    echo
    if [[ "$MANUAL" == "1" ]]; then
      echo "  Referencia medida em 1 GPU (q4, UD-Q4_K_XL):"
      echo "     64k  com KV f16   cabe"
      echo "     96k  e 131k       exigem KV q8_0"
      echo "    131k               nao aceita MTP e mmproj juntos"
      echo "    262k               exige as 2 GPUs"
      echo
      echo "  Config atual: kv $KVNAME | mtp $MTPNAME | $VISNAME | np $NP"
    else
      echo "  Medido nesta maquina. Seguir assim provavelmente resulta em"
      echo "  GGML_ASSERT(buffer) failed durante o carregamento."
    fi
    echo
    ask "Tentar mesmo assim? [S/N]: " "sSnN"
    [[ "$CHOICE" == [sS] ]] || return 1
  fi

  # Aviso separado: 2 agentes so faz sentido se os dois forem usados de
  # fato. Nao bloqueia nada, so lembra do custo.
  if [[ "$NP" == "2" ]]; then
    clear
    echo "============================================"
    echo "  CONFIRMACAO: 2 AGENTES"
    echo "============================================"
    echo
    echo "  Contexto por agente: cerca de $(( CTX / 2 )) tokens"
    echo "  Velocidade esperada: ~25 tok/s por agente (~50 agregado)"
    echo "  Com 1 agente seria:  bem mais, e $CTX de contexto"
    echo
    echo "  O agregado sobe pouco. Se os dois agentes nao trabalharem"
    echo "  ao mesmo tempo de verdade, -np 1 entrega mais."
    echo
    ask "Continuar com 2 agentes? [S/N]: " "sSnN"
    [[ "$CHOICE" == [sS] ]] || return 1
  fi

  return 0
}

# =====================================================================
#  LOOP DE CONFIGURACAO
#  Equivale aos `goto MENU_QUANT` do .bat: recusar o aviso recomeca.
# =====================================================================
while :; do
  menu_quant
  menu_vis
  menu_agentes
  menu_ctx
  menu_kv
  menu_temp
  menu_mtp
  menu_effort
  menu_gpu
  menu_template
  validate && break
done

# =====================================================================
#  START
# =====================================================================
MODEL="$BASE/$QUANT/$QUANT.gguf"
MMPROJ="$BASE/$QUANT/mmproj-BF16.gguf"
PORT=1234

if [[ ! -f "$MODEL" ]]; then
  clear
  echo "[ERRO] Nao encontrei:"
  echo "  $MODEL"
  echo
  ls -1 "$BASE" 2>/dev/null
  echo
  read -r -p "Enter para sair..."
  exit 1
fi

if [[ "$VIS" == "1" && ! -f "$MMPROJ" ]]; then
  clear
  echo "[ERRO] Visao pedida mas nao encontrei o mmproj:"
  echo "  $MMPROJ"
  echo
  read -r -p "Enter para sair..."
  exit 1
fi

clear
echo "Iniciando $QUANT | ctx $CTX | np $NP | kv $KVNAME | mtp $MTPNAME | temp $TEMPV | $VISNAME | esforco $EFFORT | teto $THINKBUDGET | tpl $TPLNAME"
echo
echo "  No log, confira:"
echo "    n_slots = $NP   e o n_ctx_slot resultante"
echo "    draft acceptance e mean len - anote junto com qualquer tok/s"
if [[ "$MID" == "1" ]]; then
  echo "    mean len encostando em $(( ${MTPNAME#n} + 1 )) significa n-max saturado"
fi
echo

# As aspas do bash tornam desnecessario o truque do .bat de proteger
# espaco em branco no fim da linha.
export LLAMA_ARG_CHAT_TEMPLATE_KWARGS="{\"preserve_thinking\":true,\"reasoning_effort\":\"$EFFORT\"}"

# ---------------------------------------------------------------------
#  A linha de comando e montada UMA vez, no array ARGS. O arquivo salvo
#  em history e o servidor que sobe aqui usam o MESMO array, entao nao
#  ha como um sair diferente do outro.
#
#  Retiradas por serem os proprios defaults do build b10356:
#    -b 2048              (ja e o default, mas voltamos a passa-lo
#                          explicitamente com -np 2; ver BATCHARGS)
#    -kvu                 (ja vem habilitado)
#    --ctx-checkpoints 16 (o default e 32; 16 REDUZIA o cache)
#
#  Retirado por ser no-op na pratica:
#    --backend-sampling   (o llama.cpp desliga sozinho quando ha
#                          grammar, e todo cliente de agente usa)
#
#  Sobre BATCHARGS:
#    -np 1  -> -ub 1024        (medido: melhor prefill sem perder geracao)
#    -np 2  -> -b 512 -ub 512  (nao acelera nada, mas evita que o prefill
#                               de um slot congele a geracao do outro;
#                               com -b 2048 a geracao do outro slot cai
#                               para 2-4 tok/s durante prompts grandes)
#
#  -t 8 nao mostrou efeito mensuravel contra -t 4, mas tambem nao custa.
# ---------------------------------------------------------------------
ARGS=("$LLAMA_SERVER" -m "$MODEL")
[[ "$VIS" == "1" ]] && ARGS+=(--mmproj "$MMPROJ" --image-min-tokens 1024)
ARGS+=(--alias "$QUANT")
ARGS+=(-c "$CTX" -ngl 99)
ARGS+=("${GPUARGS[@]}" "${KVARGS[@]}" "${MTPARGS[@]}")
ARGS+=(--flash-attn on)
ARGS+=("${BATCHARGS[@]}" -t 8 -tb 8 -np "$NP" -n -1)
ARGS+=(--temp "$TEMPV" --top-p 0.95 --top-k 20 --min-p 0 --repeat-penalty 1)
ARGS+=(--no-context-shift --reasoning on --reasoning-budget "$THINKBUDGET")
ARGS+=(--reasoning-budget-message "$THINKMSG")
ARGS+=(--cache-ram 16384 --jinja --metrics)
# Vazio quando o menu escolheu o template do proprio GGUF - a expansao
# de um array vazio some da linha, e o comportamento fica o antigo.
ARGS+=("${TPLARGS[@]}")
ARGS+=(--host 0.0.0.0 --port "$PORT")
ARGS+=(--cors-origins "http://192.168.18.223:$PORT")

# ---------------------------------------------------------------------
#  Historico: um .sh pronto para repetir exatamente esta config.
#  O .bat chamava o PowerShell so para ter um carimbo independente do
#  locale; em Linux o `date` ja e fixo e ordenavel.
# ---------------------------------------------------------------------
HISTDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/history"
mkdir -p "$HISTDIR"
STAMP="$(date +%Y-%m-%d_%H-%M)"
HISTFILE_OUT="$HISTDIR/$(basename "${BASH_SOURCE[0]}" .sh)_${STAMP}.sh"

{
  echo '#!/usr/bin/env bash'
  echo "# Gerado por $(basename "${BASH_SOURCE[0]}") em $STAMP"
  echo "# $QUANT | ctx $CTX | np $NP | kv $KVNAME | mtp $MTPNAME | temp $TEMPV | $VISNAME | esforco $EFFORT | teto $THINKBUDGET | tpl $TPLNAME"
  echo "printf '\\033]0;%s\\007' '$QUANT - ${CID}k $KVNAME np$NP mtp-$MTPNAME $TID $EFFORT'"
  if [[ -n "${CUDA_VISIBLE_DEVICES:-}" ]]; then
    echo "export CUDA_VISIBLE_DEVICES=$(printf '%q' "$CUDA_VISIBLE_DEVICES")"
  else
    echo "unset CUDA_VISIBLE_DEVICES"
  fi
  # Aspas simples em vez de %q so por legibilidade: o %q escaparia cada
  # aspa e chave com barra, e estes arquivos existem para serem lidos.
  # E seguro porque o JSON nao contem apostrofo e EFFORT vem de um
  # conjunto fixo (medium/low/xhigh).
  echo "export LLAMA_ARG_CHAT_TEMPLATE_KWARGS='$LLAMA_ARG_CHAT_TEMPLATE_KWARGS'"
  printf '%q ' "${ARGS[@]}"
  echo
  echo 'read -r -p "Enter para sair..."'
} >"$HISTFILE_OUT"
chmod +x "$HISTFILE_OUT" 2>/dev/null || true

echo "Config salva em: $HISTFILE_OUT"
echo

title "$QUANT - ${CID}k $KVNAME np$NP mtp-$MTPNAME $TID $EFFORT"

"${ARGS[@]}"

read -r -p "Enter para sair..."