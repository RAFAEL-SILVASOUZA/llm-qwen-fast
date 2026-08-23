@echo off
setlocal enabledelayedexpansion
title Qwen3.8-27B - llama-server (v4)

set "BASE=D:\models\unsloth\Qwen3.8-27B-GGUF"

:: Template de chat alternativo, oferecido no menu TEMPLATE DE CHAT.
:: %~dp0 ja vem com a barra no fim e expande para caminho absoluto, o
:: que importa porque o arquivo salvo em history\ roda de outra pasta.
set "TPLFILE=%~dp0templates\qwen3.8-claude-code.jinja"

:: ---------------------------------------------------------------
::  TETO DE PENSAMENTO - --reasoning-budget
::
::  O reasoning_effort do template e so um empurrao dentro do prompt.
::  Medido nesta maquina: com xhigh o modelo gastou 25.043 caracteres
::  pensando e NAO chegou a responder. Nenhum valor de esforco impoe
::  limite de tokens; o template nao tem como impor.
::
::  O --reasoning-budget e o limite duro: ao atingir N tokens de
::  pensamento o proprio servidor fecha a tag e obriga o modelo a
::  responder. Vale por request - nao e um total da conversa.
::
::  Nao reduz a inteligencia abaixo do teto: o que corta e a cauda em
::  que o modelo ja estava girando em falso. 8192 e cerca de 4x o
::  pensamento tipico de uma tarefa dificil no low e ainda bem abaixo
::  do estouro do xhigh.
::
::  0 desliga o pensamento, -1 volta ao ilimitado - o default do build.
::
::  A MENSAGEM - --reasoning-budget-message
::
::  Nao e uma instrucao entregue ao modelo. O sampler FORCA esses
::  tokens um a um dentro do proprio pensamento dele, com todos os
::  outros logits em -inf, e emenda a tag de fechamento em seguida
::  (common/common.h:291 e common/reasoning-budget.h:25). O modelo
::  "escreve" aquilo sem escolher e continua a partir dali.
::
::  Por isso ela e em primeira pessoa: o que faz a mensagem servir
::  nao e o significado, e fazer a transicao para a tag parecer
::  natural na sequencia de tokens. Um "Conclua agora" no imperativo
::  seria um corpo estranho no meio de um monologo.
::
::  Comeca com ponto-espaco de proposito: o corte cai no meio de uma
::  frase qualquer, e o ponto fecha o fragmento truncado.
::
::  Uma linha so. Este argumento NAO passa por string_process_escapes
::  (common/arg.cpp:864 trata apenas prompt, prefix, suffix,
::  antiprompt e seq_breakers), entao um \n iria literalmente como
::  barra-n para dentro do pensamento.
::
::  Em ingles porque o modelo pensa em ingles em tarefa tecnica, e
::  trocar de idioma no ultimo token do pensamento e a forma mais
::  provavel de fazer a resposta sair no idioma errado. O idioma da
::  resposta continua vindo do prompt do usuario.
:: ---------------------------------------------------------------
set "THINKBUDGET=8192"
set "THINKMSG=. Considering the limited time, I have to stop thinking here and answer with what I have so far, stating clearly anything that is still uncertain."

:: =====================================================================
::  BLOCO A - MEDIDO COM 1 AGENTE, PROMPT DE 59.619 TOKENS, ctx 65536
::  (UD-Q4_K_XL, 3090 Ti + 3090)
::
::    1 GPU  ub1024 mtp-n2    1066 tok/s prefill   39,3 tok/s geracao  (aceite 53%)
::    1 GPU  ub1024 mtp-n4    1068                 36,8               (aceite 33%)
::    1 GPU  ub1024 mtp-off   1159                 36,8
::    1 GPU  ub512  mtp-n4    1010                 37,5
::    1 GPU  ub2048 mtp-n4    1074                 32,1  <- ub alto derruba geracao
::    1 GPU  ub1024 kv-q8     1059                 34,6  <- q8 custa ~6%
::    2 GPUs ub1024 mtp-n4     675                 23,3  <- 37% MAIS LENTO
::
::  O que cabe em 1 GPU (24.564 MiB), UD-Q4_K_XL:
::    ctx    KV     MTP  mmproj  resultado   VRAM usada
::     64k   f16    n2   sim     OK          23.696 MiB
::     96k   q8_0   n2   sim     OK          23.422 MiB
::    131k   q8_0   n2   NAO     OK          23.767 MiB
::    131k   q8_0   off  sim     OK          23.404 MiB
::    131k   q8_0   n2   sim     CRASH
::    131k   f16    off  NAO     CRASH
::    262k   qualquer coisa      so com 2 GPUs
::
::  A PEGADINHA: o MTP cria um SEGUNDO contexto com o mesmo n_ctx
::  (common/speculative.cpp:2364 -> llama_init_from_model com os mesmos
::  cparams). Ou seja, ligar MTP DOBRA o custo de KV. Ele herda o q8_0
::  do cache principal, mas continua sendo um KV inteiro a mais.
::  Em 131k voce escolhe: ou MTP, ou mmproj. Nao cabem os dois.
::  Confirmacao no log: aparecem DUAS linhas "rounding down to N" quando
::  o MTP esta ligado, uma para cada contexto.
:: =====================================================================
::  BLOCO B - MEDIDO COM PROMPTS CURTOS (~500 tokens), Q6_K e Q4
::
::  ATENCAO: o BLOCO B nao substitui o A. Prompt curto e prompt de 59k
::  medem coisas diferentes - com KV grande o custo por passo sobe e as
::  proporcoes mudam. O 2-GPU penalty aparece como 20% aqui e 37% la.
::
::  A VARIAVEL QUE DOMINA TUDO E O ACEITE DE DRAFT.
::  Ele oscilou de 0,47 a 0,90 entre rodadas identicas, movendo a
::  geracao de 31 para 66 tok/s. Isso e maior que sistema operacional,
::  quantizacao e topologia de GPU somados. So compare medicoes com
::  aceite parecido - o numero sai em toda linha "draft acceptance".
::
::  Comparacoes validas (aceite entre 0,47 e 0,53), 1 agente:
::    WSL2    Q6_K  2 GPUs  aceite 0,484   30,98 tok/s
::    Windows Q6_K  2 GPUs  aceite 0,474   32,74
::    Windows Q4    2 GPUs  aceite 0,487   35,39
::    Windows Q4    1 GPU   aceite 0,527   44,41
::
::  Efeitos isolados:
::    Windows nativo vs WSL2 ......... +6 a 8%
::    Q4 vs Q6_K ..................... +7%
::    1 GPU vs 2 GPUs ................ +20% (prompt curto)
::
::  Com 2 AGENTES simultaneos (2 GPUs, Q4):
::    ~25 tok/s por agente, ~50 agregado.
::    A queda pela metade e real e NAO tem conserto por flags: o custo
::    por forward pass e dominado por overhead fixo (~38 ms), e overhead
::    fixo e justamente o que o batching nao amortiza.
::
::  NAO tiveram efeito mensuravel (todos dentro do ruido de 5%):
::    --backend-sampling / -t 8 vs -t 4 / -b 512 vs -b 2048 /
::    mtp n2 vs n3 com 2 agentes
::
::  NAO FUNCIONA nesta build:
::    -sm row  ->  "device CUDA0 does not support split buffers"
::                 (gate introduzido pelo commit 74976e1, build ~b9890)
:: =====================================================================

:MENU_QUANT
cls
echo ===============================
echo   MODELO
echo ===============================
echo   [1] UD-Q4_K_XL   ~17 GB   (unico que roda bem em 1 GPU, e 7%% mais rapido)
echo   [2] Q6_K         ~21 GB   (exige 2 GPUs na pratica)
echo   [3] Q8_0         ~27 GB   (exige 2 GPUs)
echo.
choice /c 123 /n /m "Escolha [1-3]: "
if errorlevel 3 (set "QUANT=Qwen3.8-27B-Q8_0"       & set "QID=q8"  & goto MENU_GPU)
if errorlevel 2 (set "QUANT=Qwen3.8-27B-Q6_K"       & set "QID=q6"  & goto MENU_GPU)
if errorlevel 1 (set "QUANT=Qwen3.8-27B-UD-Q4_K_XL" & set "QID=q4"  & goto MENU_GPU)

:: A ORDEM DOS MENUS SEGUE A DEPENDENCIA DAS ESCOLHAS:
::   modelo -> GPUs -> split -ts -> visao -> agentes -> contexto -> KV
::   -> MTP -> temperatura -> esforco -> validacao
:: Quantas placas ha e o que limita visao, contexto, KV e MTP, entao a
:: escolha de GPU vem ANTES deles. Antes ela ficava por ultimo e voce
:: escolhia 131k sem saber ainda se teria uma ou duas placas.
:: Dentro de cada menu as opcoes ficam em ordem crescente (temperatura,
:: n-max do MTP, esforco), nao em ordem de preferencia.

:MENU_GPU
cls
echo Modelo: %QUANT%
echo.
echo ===============================
echo   GPUs
echo ===============================
echo   [1] Somente GPU 0 (3090 Ti)  - RECOMENDADO se couber
echo   [2] Somente GPU 1 (3090)
echo   [3] Ambas (split por camada) - so quando NAO couber em uma
echo.
echo   Medido, prompt 59k: 2 GPUs = 675 tok/s prefill e 23,3 de geracao,
echo   contra 1066 / 39,3 em uma so - 37%% mais lento.
echo   Medido, prompt curto e aceite igualado: 20%% mais lento.
echo   Em qualquer dos dois casos o split soma VRAM, nao velocidade.
echo.
echo   -sm row nao funciona nesta build ("does not support split
echo   buffers"), entao o split por camada e a unica opcao com 2 GPUs.
echo.
echo   ALTERNATIVA A 2 AGENTES: em vez de um servidor com -np 2 nas
echo   duas placas, suba DOIS servidores de 1 agente, um por placa
echo   (portas 1234 e 1235). Cada agente fica com uma GPU inteira.
echo   Custa contexto (cabe ~96k a 131k por placa com Q4 + KV q8_0),
echo   mas cada um roda a ~44 tok/s em vez de ~25.
echo.
choice /c 123 /n /m "Escolha [1-3]: "

set "CUDA_VISIBLE_DEVICES="
set "GPUARGS="
set "MULTI=0"
set "TS="

if errorlevel 3 (set "MULTI=1" & goto MENU_TS)
if errorlevel 2 (set "CUDA_VISIBLE_DEVICES=1" & set "GPUNAME=gpu1" & goto MENU_VIS)
if errorlevel 1 (set "CUDA_VISIBLE_DEVICES=0" & set "GPUNAME=gpu0" & goto MENU_VIS)

:MENU_TS
cls
echo Modelo: %QUANT%   GPU: ambas
echo.
echo ===============================
echo   SPLIT POR CAMADA (-ts)
echo ===============================
echo   [1] 1.0,1.0    - metade em cada placa
echo   [2] 1.05,1.0   - quase meio a meio, sobra um pouco para a GPU 0
echo   [3] 1.1,0.9    - empurra mais camadas para a GPU 0 (3090 Ti)
echo   [4] Digitar manualmente
echo.
echo   O -ts e uma PROPORCAO, nao uma quantidade: o llama.cpp divide as
echo   camadas na razao entre os numeros, entao 1.05,1.0 e 21,20 dao o
echo   mesmo resultado. A ordem segue o indice CUDA - o primeiro valor
echo   e sempre a GPU 0.
echo.
echo   Por que nao deixar 1.0,1.0 fixo: as duas placas tem 24 GB, mas o
echo   KV, o buffer de compute e o mmproj nao se distribuem igual entre
echo   elas. Mexer aqui e o ajuste fino de quando uma das duas estoura a
echo   VRAM por pouco - e qual delas estoura depende da config, por isso
echo   o valor passou a ser escolhido em vez de ficar cravado no script.
echo.
choice /c 1234 /n /m "Escolha [1-4]: "
if errorlevel 4 goto MENU_TS_MANUAL
if errorlevel 3 (set "TS=1.1,0.9"  & goto MENU_TS_SET)
if errorlevel 2 (set "TS=1.05,1.0" & goto MENU_TS_SET)
if errorlevel 1 (set "TS=1.0,1.0"  & goto MENU_TS_SET)

:MENU_TS_MANUAL
cls
echo Modelo: %QUANT%   GPU: ambas
echo.
echo ===============================
echo   SPLIT POR CAMADA - VALOR MANUAL
echo ===============================
echo.
echo   Dois numeros separados por virgula, na ordem GPU0,GPU1.
echo   Exemplos: 1.2,0.8   ou   1,1   ou   0.9,1.1
echo.
set "TSIN="
set /p "TSIN=Proporcao (ex: 1.05,1.0): "

:: Mesma checagem sem regex do contexto manual: com digitos, ponto e
:: virgula como delims, o corpo do for so executa se sobrar lixo.
set "BADTS="
if not defined TSIN set "BADTS=1"
if defined TSIN for /f "delims=0123456789.," %%a in ("%TSIN%") do set "BADTS=1"
:: Sem virgula viraria um -ts de um valor so, e com duas placas visiveis
:: isso joga tudo na GPU 0.
if defined TSIN if "%TSIN%"=="%TSIN:,=%" set "BADTS=1"
if defined BADTS (
  echo.
  echo   Valor invalido: use dois numeros separados por virgula.
  pause
  goto MENU_TS_MANUAL
)

set "TS=%TSIN%"
goto MENU_TS_SET

:MENU_TS_SET
set "GPUARGS=-sm layer -ts %TS%"
set "GPUNAME=2gpus ts %TS%"
goto MENU_VIS

:MENU_VIS
cls
echo Modelo: %QUANT%   GPU: %GPUNAME%
echo.
echo ===============================
echo   VISAO (mmproj)
echo ===============================
echo   [1] Nao carregar  - libera ~1,5 GB, permite 131k em 1 GPU
echo   [2] Carregar      - necessario para imagens
echo.
echo   Alem da VRAM, carregar o mmproj desliga o reaproveitamento de
echo   cache por deslocamento (server-context.cpp:3227 poe
echo   can_cache_reuse = false quando ha mtmd).
echo.
choice /c 12 /n /m "Escolha [1-2]: "
if errorlevel 2 (set "VIS=1" & set "VISNAME=com-visao" & goto MENU_AGENTES)
if errorlevel 1 (set "VIS=0" & set "VISNAME=sem-visao" & goto MENU_AGENTES)

:MENU_AGENTES
cls
echo Modelo: %QUANT%   GPU: %GPUNAME%   Visao: %VISNAME%
echo.
echo ===============================
echo   AGENTES SIMULTANEOS
echo ===============================
echo   [1] 1 agente   - toda a velocidade e todo o contexto para um so
echo   [2] 2 agentes  - contexto DIVIDIDO por 2, velocidade por agente
echo                    cai para cerca de metade
echo.
echo   -c e o orcamento TOTAL de KV, nao por slot. Com 2 agentes e
echo   -c 262144, cada um recebe 131072. Para 262144 em cada seriam
echo   necessarios -c 524288, que nao cabe nem com as duas placas.
echo.
echo   Medido: 2 agentes = ~25 tok/s cada, ~50 agregado.
echo           1 agente  = ~35 a 44 tok/s (depende do aceite de draft).
echo   O agregado quase nao sobe com 2 agentes. Se os dois nao forem
echo   usados de verdade ao mesmo tempo, fique com 1.
echo.
choice /c 12 /n /m "Escolha [1-2]: "
if errorlevel 2 (set "NP=2" & set "BATCHARGS=-b 512 -ub 512" & goto MENU_CTX)
if errorlevel 1 (set "NP=1" & set "BATCHARGS=-ub 1024"       & goto MENU_CTX)

:MENU_CTX
cls
echo Modelo: %QUANT%   GPU: %GPUNAME%   Visao: %VISNAME%   Agentes: %NP%
echo.
echo ===============================
echo   CONTEXTO (TOTAL, dividido entre os agentes)
echo ===============================
echo   [1]  64K   (65536)
echo   [2]  96K   (98304)
echo   [3] 131K  (131072)
echo   [4] 262K  (262144)  - nativo, exige 2 GPUs
echo   [5] 400K  (400000)  - so faz sentido com 2 agentes (200k cada)
echo   [6] Digitar manualmente
echo.
if "%NP%"=="2" echo   Lembre: com 2 agentes cada um fica com METADE do valor acima.
echo.
choice /c 123456 /n /m "Escolha [1-6]: "
if errorlevel 6 goto MENU_CTX_MANUAL
if errorlevel 5 (set "CTX=400000" & set "CID=390" & set "CTXMANUAL=0" & goto MENU_KV)
if errorlevel 4 (set "CTX=262144" & set "CID=262" & set "CTXMANUAL=0" & goto MENU_KV)
if errorlevel 3 (set "CTX=131072" & set "CID=131" & set "CTXMANUAL=0" & goto MENU_KV)
if errorlevel 2 (set "CTX=98304"  & set "CID=96"  & set "CTXMANUAL=0" & goto MENU_KV)
if errorlevel 1 (set "CTX=65536"  & set "CID=64"  & set "CTXMANUAL=0" & goto MENU_KV)

:MENU_CTX_MANUAL
cls
echo Modelo: %QUANT%   GPU: %GPUNAME%   Visao: %VISNAME%   Agentes: %NP%
echo.
echo ===============================
echo   CONTEXTO - VALOR MANUAL
echo ===============================
echo.
set "CTXIN="
set /p "CTXIN=Tokens de contexto TOTAL (ex: 80000): "

:: Checagem de digitos sem regex: com todos os algarismos como delims, o
:: corpo do for so executa se sobrar algum caractere nao-numerico.
set "BAD="
if not defined CTXIN set "BAD=1"
if defined CTXIN for /f "delims=0123456789" %%a in ("%CTXIN%") do set "BAD=1"
if defined BAD (
  echo.
  echo   Valor invalido: use apenas digitos.
  pause
  goto MENU_CTX_MANUAL
)

:: Zeros a esquerda tem de sair ANTES do set /a: a aritmetica do cmd le
:: 0100 como octal e devolveria 64.
:STRIP_ZERO
if "%CTXIN:~0,1%"=="0" if not "%CTXIN%"=="0" (set "CTXIN=%CTXIN:~1%" & goto STRIP_ZERO)

set /a "CTXN=%CTXIN%"

:: Com -np 1 o micro-batch e 1024; com -np 2 e 512 mas o contexto ainda
:: precisa sobrar para os dois slots. O piso de 2048 cobre os dois casos.
if %CTXN% LSS 2048 (
  echo.
  echo   Minimo 2048.
  pause
  goto MENU_CTX_MANUAL
)

:: Com 2 agentes o llama.cpp arredonda n_ctx para baixo ate ficar
:: divisivel por n_seq_max. Avisa aqui para o valor nao surpreender.
if "%NP%"=="2" (
  set /a "PORSLOT=%CTXN%/2"
  echo.
  echo   Com 2 agentes isso da cerca de !PORSLOT! tokens por agente.
  echo   O servidor pode arredondar para baixo - confira a linha
  echo   "n_ctx_slot" no log de carregamento.
  echo.
  pause
)

if %CTXN% GTR 262144 (
  echo.
  if "%NP%"=="1" (
    echo   %CTXN% passa do contexto nativo do modelo ^(262144^).
    echo   Sem rope/YaRN configurado a qualidade degrada acima disso.
    echo.
    choice /c SN /n /m "  Usar mesmo assim? [S/N]: "
    if errorlevel 2 goto MENU_CTX_MANUAL
  ) else (
    echo   Com 2 agentes o limite por slot continua sendo 262144.
    echo   Um total acima de 524288 seria desperdicio.
    echo.
    pause
  )
)

set "CTX=%CTXN%"
:: Rotulo para o titulo e o nome do arquivo de history. Os CID dos presets
:: misturam /1024 (64, 96) com /1000 (131, 262); aqui e' sempre /1024.
:: Efeito: digitar 131072 rotula 128k, nao 131k.
set /a "CID=%CTXN%/1024"
set "CTXMANUAL=1"
goto MENU_KV

:MENU_KV
cls
echo Modelo: %QUANT%   GPU: %GPUNAME%   Visao: %VISNAME%   Agentes: %NP%
echo Contexto: %CTX%
echo.
echo ===============================
echo   CACHE KV
echo ===============================
echo   [1] Q8_0   - metade da VRAM, custa ~6%% de geracao
echo   [2] F16    - geracao mais rapida, so cabe ate 64k
echo.
echo   Perder 6%% com q8_0 e muito melhor do que perder 20 a 37%%
echo   caindo para o split de 2 GPUs.
echo.
choice /c 12 /n /m "Escolha [1-2]: "
if errorlevel 2 (set "KVARGS="                                       & set "KVNAME=f16"  & set "KID=f16" & goto MENU_MTP)
if errorlevel 1 (set "KVARGS=--cache-type-k q8_0 --cache-type-v q8_0" & set "KVNAME=q8_0" & set "KID=q8"  & goto MENU_MTP)

:MENU_MTP
cls
echo Modelo: %QUANT%   GPU: %GPUNAME%   Visao: %VISNAME%   Agentes: %NP%
echo Contexto: %CTX%   KV: %KVNAME%
echo.
echo ===============================
echo   MTP (decodificacao especulativa)
echo ===============================
echo   [1] Desligado         - 36,8 tok/s, prefill 9%% mais rapido,
echo                           e economiza um KV inteiro de VRAM
echo   [2] Ligado (n-max 2)  - 39,3 tok/s, aceite 53%% (prompt 59k, 1 GPU)
echo   [3] Ligado (n-max 3)  - empata com n2 em 2 agentes; melhor que n2
echo                           com 1 agente. Padrao razoavel.
echo   [4] Ligado (n-max 4)  - 36,8 tok/s, aceite 33%%
echo.
echo   O ganho do MTP depende inteiramente do aceite de draft, e o
echo   aceite depende da temperatura. Com --temp 1 o aceite fica em
echo   0,47-0,53 e o MTP rende pouco. Veja o menu de temperatura.
echo   Se faltar VRAM, esta e a primeira coisa a desligar.
echo   n-max 6 trava este build - nao usar.
echo   O custo de VRAM do MTP e o mesmo em n2, n3 ou n4: o segundo
echo   contexto e criado com o n_ctx inteiro, independente do n-max.
echo.
choice /c 1234 /n /m "Escolha [1-4]: "
if errorlevel 4 (set "MTPARGS=--spec-type draft-mtp --spec-draft-n-max 4" & set "MTPNAME=n4"  & set "MID=1" & goto MENU_TEMP)
if errorlevel 3 (set "MTPARGS=--spec-type draft-mtp --spec-draft-n-max 3" & set "MTPNAME=n3"  & set "MID=1" & goto MENU_TEMP)
if errorlevel 2 (set "MTPARGS=--spec-type draft-mtp --spec-draft-n-max 2" & set "MTPNAME=n2"  & set "MID=1" & goto MENU_TEMP)
if errorlevel 1 (set "MTPARGS="                                           & set "MTPNAME=off" & set "MID=0" & goto MENU_TEMP)

:MENU_TEMP
cls
echo Modelo: %QUANT%   GPU: %GPUNAME%   Visao: %VISNAME%   Agentes: %NP%
echo Contexto: %CTX%   KV: %KVNAME%   MTP: %MTPNAME%
echo.
echo ===============================
echo   TEMPERATURA
echo ===============================
echo   [1] 0.3   - saida quase deterministica; NAO MEDIDO AINDA
echo   [2] 0.6   - deve elevar o aceite de draft; NAO MEDIDO AINDA
echo   [3] 1.0   - recomendacao oficial do Qwen (com top-p 0,95 / top-k 20)
echo.
echo   POR QUE ISTO ESTA AQUI: o aceite de draft e a maior variavel de
echo   desempenho da maquina (0,47 a 0,90 = 31 a 66 tok/s). Temperatura
echo   alta espalha a distribuicao do modelo-alvo, o rascunho do MTP
echo   coincide menos, e o aceite cai.
echo.
echo   HIPOTESE A TESTAR: com temp 0,6 o aceite subiria para ~0,65-0,70,
echo   o mean len iria de 2,4 para ~3,0 e a geracao ganharia ~25%%.
echo   Isso seria mais do que TODAS as outras flags juntas.
echo.
echo   Como validar: mesma pergunta, dois valores de temperatura,
echo   comparando a linha "draft acceptance" no log. Descarte as 3
echo   primeiras requisicoes (espere "graphs reused" passar de 150).
echo.
echo   Custo: menos diversidade na saida. Para agentes que executam
echo   tarefas isso costuma ser neutro ou ate positivo.
echo.
choice /c 123 /n /m "Escolha [1-3]: "
if errorlevel 3 (set "TEMPV=1"   & set "TID=t10" & goto MENU_EFFORT)
if errorlevel 2 (set "TEMPV=0.6" & set "TID=t06" & goto MENU_EFFORT)
if errorlevel 1 (set "TEMPV=0.3" & set "TID=t03" & goto MENU_EFFORT)

:MENU_EFFORT
cls
echo Modelo: %QUANT%   GPU: %GPUNAME%   Visao: %VISNAME%   Agentes: %NP%
echo Contexto: %CTX%   KV: %KVNAME%   MTP: %MTPNAME%   Temp: %TEMPV%
echo.
echo ===============================
echo   ESFORCO DE RACIOCINIO (padrao)
echo ===============================
echo   [1] low     - unico que pede brevidade de fato
echo   [2] medium  - NAO e um meio-termo: neste valor o template do
echo                 modelo nao injeta instrucao nenhuma (string vazia)
echo   [3] xhigh   - NAO recomende como padrao: no teste gastou
echo                 16.000 tokens pensando e nao chegou a responder
echo.
echo   A escala real e: low (freia) / medium (silencio) / xhigh (acelera).
echo   "high" o template remapeia silenciosamente para xhigh, e a ausencia
echo   do parametro tambem cai em xhigh.
echo.
echo   Medido nesta maquina (caracteres de pensamento):
echo     tarefa facil:   low 1.454   medium 1.639   xhigh 1.517  (ruido)
echo     tarefa dificil: low 3.171 e respondeu; xhigh 25.043 e nao respondeu
echo   Em tarefa curta o ajuste nao aparece; em tarefa aberta vale 8x.
echo   E um empurrao, nao um teto: o template nao impoe limite de tokens.
echo   Quem impoe o teto e o --reasoning-budget %THINKBUDGET% da linha de
echo   comando: ao chegar nesse numero de tokens de pensamento o servidor
echo   fecha a tag sozinho e o modelo tem de responder. Por isso o xhigh
echo   aqui nao trava mais - ele acelera ate o teto e para.
echo.
echo   O cliente sobrescreve por request com:
echo     "chat_template_kwargs": {"reasoning_effort": "xhigh"}
echo   Tem de ser DENTRO de chat_template_kwargs. Um "reasoning_effort"
echo   no topo do JSON (estilo OpenAI) este servidor ignora.
echo.
choice /c 123 /n /m "Escolha [1-3]: "
if errorlevel 3 (set "EFFORT=xhigh"  & goto MENU_TEMPLATE)
if errorlevel 2 (set "EFFORT=medium" & goto MENU_TEMPLATE)
if errorlevel 1 (set "EFFORT=low"    & goto MENU_TEMPLATE)

:MENU_TEMPLATE
cls
echo Modelo: %QUANT%   GPU: %GPUNAME%   Visao: %VISNAME%   Agentes: %NP%
echo Contexto: %CTX%   KV: %KVNAME%   MTP: %MTPNAME%   Temp: %TEMPV%   Esforco: %EFFORT%
echo.
echo ===============================
echo   TEMPLATE DE CHAT
echo ===============================
echo   [1] do modelo    - o que vem dentro do GGUF ^(padrao^)
echo   [2] Claude Code  - copia tolerante, em templates\
echo.
echo   Escolha [2] se o cliente for o Claude Code, ou qualquer proxy
echo   Anthropic -^> OpenAI. O template do GGUF recusa mensagem "system"
echo   fora do inicio da conversa:
echo.
echo     500 ... raise_exception^('System message must be at the beginning.'^)
echo     Retrying in 1s - attempt 4/10
echo.
echo   O Claude Code injeta system-reminder no MEIO da conversa a cada
echo   turno, entao o erro e deterministico e o retry nunca passa: a
echo   mensagem continua la no request seguinte. Nao ha o que ajustar
echo   no cliente - quem recusa e o template.
echo.
echo   A copia troca 4 raise_exception por fallback: system fora do
echo   inicio vira um turno system inline; role e bloco de conteudo
echo   desconhecidos nao derrubam mais o request. Fora isso e o mesmo
echo   arquivo - conversa que o original ja aceitava sai token a token
echo   igual ^(conferido^), entao [2] nao custa nada em qualidade. Os
echo   raise de tool_call ficaram de proposito: ali um fallback daria
echo   chamada de ferramenta errada em silencio, pior que um 500.
echo.
choice /c 12 /n /m "Escolha [1-2]: "
if errorlevel 2 goto MENU_TEMPLATE_CC
set "TPLARGS=" & set "TPLNAME=do-modelo"
goto VALIDATE

:MENU_TEMPLATE_CC
if not exist "%TPLFILE%" (
  cls
  echo ============================================
  echo   ATENCAO: template nao encontrado
  echo ============================================
  echo.
  echo   %TPLFILE%
  echo.
  echo   O arquivo faz parte do repositorio. Se ele sumiu, da para
  echo   regerar: pegue o template do GGUF com
  echo     curl -s http://localhost:1234/props
  echo   e troque os raise_exception como descrito no cabecalho dele.
  echo.
  pause
  goto MENU_TEMPLATE
)
set "TPLARGS=--chat-template-file "%TPLFILE%""
set "TPLNAME=claude-code"
goto VALIDATE

:VALIDATE
:: Bloqueia combinacoes que foram medidas como impossiveis em 1 GPU.
set "WARN="
set "WMANUAL="

:: Um valor manual nao casa com nenhum dos if de preset abaixo, entao
:: teria passado sem aviso nenhum. Vale tambem com 2 GPUs: "nao medido"
:: nao depende de quantas placas ha.
if "%CTXMANUAL%"=="1" (
  set "WARN=contexto manual (%CTX%) - esta combinacao nao foi medida."
  set "WMANUAL=1"
  goto VALIDATE_SHOW
)

if "%MULTI%"=="1" goto VALIDATE_SHOW

if not "%QID%"=="q4" set "WARN=%QUANT% nao cabe em 1 GPU - use as duas."

if "%QID%"=="q4" (
  if "%CID%"=="390" set "WARN=400k exige as 2 GPUs."
  if "%CID%"=="262" set "WARN=262k exige as 2 GPUs."
  if "%CID%"=="131" (
    if "%KID%"=="f16" set "WARN=131k com KV f16 nao cabe em 1 GPU - use q8_0."
    if "%KID%"=="q8" (
      if "%MID%"=="1" if "%VIS%"=="1" set "WARN=131k + MTP + mmproj nao cabe. Desligue o MTP OU a visao."
    )
  )
  if "%CID%"=="96" (
    if "%KID%"=="f16" set "WARN=96k com KV f16 provavelmente nao cabe - use q8_0."
  )
)

:VALIDATE_SHOW
:: !WARN! com expansao RETARDADA, nao %WARN%. O aviso de contexto manual
:: contem parenteses - "(70000)" - e dentro de um bloco ( ... ) o %WARN%
:: expandiria em tempo de parse, fazendo esse ")" fechar o if antes da
:: hora e o resto da frase virar comando ("- foi inesperado neste
:: momento"). Com !WARN! a expansao ocorre depois do parse.
if not "!WARN!"=="" (
  cls
  echo ============================================
  echo   ATENCAO: !WARN!
  echo ============================================
  echo.
  if "!WMANUAL!"=="1" (
    echo   Referencia medida em 1 GPU ^(q4, UD-Q4_K_XL^):
    echo      64k  com KV f16   cabe
    echo      96k  e 131k       exigem KV q8_0
    echo     131k               nao aceita MTP e mmproj juntos
    echo     262k               exige as 2 GPUs
    echo.
    echo   Config atual: !GPUNAME! ^| kv !KVNAME! ^| mtp !MTPNAME! ^| !VISNAME! ^| np !NP!
  ) else (
    echo   Medido nesta maquina. Seguir assim provavelmente resulta em
    echo   GGML_ASSERT^(buffer^) failed durante o carregamento.
  )
  echo.
  choice /c SN /n /m "Tentar mesmo assim? [S/N]: "
  if errorlevel 2 goto MENU_QUANT
)

:: Aviso separado: 2 agentes so faz sentido se os dois forem usados de
:: fato. Nao bloqueia nada, so lembra do custo.
if "%NP%"=="2" (
  set /a "PORSLOT2=%CTX%/2"
  cls
  echo ============================================
  echo   CONFIRMACAO: 2 AGENTES
  echo ============================================
  echo.
  echo   Contexto por agente: cerca de !PORSLOT2! tokens
  echo   Velocidade esperada: ~25 tok/s por agente ^(~50 agregado^)
  echo   Com 1 agente seria:  ~35 a 44 tok/s e !CTX! de contexto
  echo.
  echo   O agregado sobe pouco. Se os dois agentes nao trabalharem
  echo   ao mesmo tempo de verdade, -np 1 entrega mais.
  echo.
  choice /c SN /n /m "Continuar com 2 agentes? [S/N]: "
  if errorlevel 2 goto MENU_AGENTES
)

:START_SERVER
set "MODEL=%BASE%\%QUANT%\%QUANT%.gguf"
set "MMPROJ=%BASE%\%QUANT%\mmproj-BF16.gguf"

if not exist "%MODEL%" (
  cls
  echo [ERRO] Nao encontrei:
  echo   %MODEL%
  echo.
  dir /b /ad "%BASE%"
  echo.
  pause & exit /b 1
)

set "MMARGS="
if "%VIS%"=="1" set "MMARGS=--mmproj "%MMPROJ%" --image-min-tokens 1024"

cls
echo Iniciando %QUANT% ^| %GPUNAME% ^| ctx %CTX% ^| np %NP% ^| kv %KVNAME% ^| mtp %MTPNAME% ^| temp %TEMPV% ^| %VISNAME% ^| esforco %EFFORT% ^| teto %THINKBUDGET% ^| tpl %TPLNAME%
echo.
echo   No log, confira:
echo     n_slots = %NP%   e o n_ctx_slot resultante
echo     "draft acceptance" - anote junto com qualquer medicao de tok/s
echo.

:: As aspas externas protegem contra espaco em branco no fim da linha.
:: O "set VAR=..." sem aspas incluiria esse espaco dentro do JSON.
set "LLAMA_ARG_CHAT_TEMPLATE_KWARGS={"preserve_thinking":true,"reasoning_effort":"%EFFORT%"}"

:: A linha de comando e montada UMA vez, em %CMDLINE%. O arquivo salvo em
:: history e o servidor que sobe aqui usam a mesma string, entao nao ha
:: como um sair diferente do outro.
::
:: Retiradas por serem os proprios defaults do build 10356:
::   -b 2048              (ja e o default)
::   -kvu                 (ja vem habilitado)
::   --ctx-checkpoints 16 (o default e 32; 16 REDUZIA o cache)
::
:: Sobre %BATCHARGS%:
::   -np 1  -> -ub 1024        (medido: melhor prefill sem perder geracao)
::   -np 2  -> -b 512 -ub 512  (nao acelera nada, mas evita que o prefill
::                              de um slot congele a geracao do outro;
::                              com -b 2048 a geracao do outro slot cai
::                              para 2-4 tok/s durante prompts grandes)
::
:: -t 8 e --backend-sampling nao mostraram efeito mensuravel, mas tambem
:: nao custam nada. Mantidos.
set "CMDLINE=llama-server -m "%MODEL%""
if "%VIS%"=="1" set "CMDLINE=%CMDLINE% --mmproj "%MMPROJ%" --image-min-tokens 1024"
set "CMDLINE=%CMDLINE% --alias "%QUANT%""
set "CMDLINE=%CMDLINE% -c %CTX% -ngl 99 %GPUARGS% %KVARGS% %MTPARGS% --flash-attn on"
set "CMDLINE=%CMDLINE% %BATCHARGS% -t 8 -tb 8 -np %NP% -n -1 --backend-sampling"
set "CMDLINE=%CMDLINE% --temp %TEMPV% --top-p 0.95 --top-k 20 --min-p 0 --repeat-penalty 1"
set "CMDLINE=%CMDLINE% --no-context-shift --reasoning on --reasoning-budget %THINKBUDGET%"
set "CMDLINE=%CMDLINE% --reasoning-budget-message "%THINKMSG%""
set "CMDLINE=%CMDLINE% --cache-ram 16384 --jinja --metrics"
:: --chat-template-file so entra se o menu pediu; sem ele o llama-server
:: usa o template que vem dentro do GGUF, que e o comportamento antigo.
if defined TPLARGS set "CMDLINE=%CMDLINE% %TPLARGS%"
set "CMDLINE=%CMDLINE% --host 0.0.0.0 --port 1234"
set "CMDLINE=%CMDLINE% --cors-origins "http://192.168.18.223:1234""

:: ---------------------------------------------------------------
::  Historico: um .bat pronto para repetir exatamente esta config.
::  %DATE% e %TIME% dependem do locale do Windows, por isso o
::  carimbo vem do PowerShell (formato fixo, ordenavel).
:: ---------------------------------------------------------------
set "HISTDIR=%~dp0history"
if not exist "%HISTDIR%" mkdir "%HISTDIR%"
for /f "usebackq delims=" %%i in (`powershell -NoProfile -Command "Get-Date -Format yyyy-MM-dd_HH-mm"`) do set "STAMP=%%i"
set "HISTFILE=%HISTDIR%\%~n0_%STAMP%.bat"

 >"%HISTFILE%" echo @echo off
>>"%HISTFILE%" echo :: Gerado por %~nx0 em %STAMP%
>>"%HISTFILE%" echo :: %QUANT% ^| %GPUNAME% ^| ctx %CTX% ^| np %NP% ^| kv %KVNAME% ^| mtp %MTPNAME% ^| temp %TEMPV% ^| %VISNAME% ^| esforco %EFFORT% ^| teto %THINKBUDGET% ^| tpl %TPLNAME%
>>"%HISTFILE%" echo title %QUANT% - %CID%k %KVNAME% np%NP% mtp-%MTPNAME% %TID% %EFFORT% %GPUNAME%
>>"%HISTFILE%" echo set "CUDA_VISIBLE_DEVICES=%CUDA_VISIBLE_DEVICES%"
>>"%HISTFILE%" echo set "LLAMA_ARG_CHAT_TEMPLATE_KWARGS=%LLAMA_ARG_CHAT_TEMPLATE_KWARGS%"
>>"%HISTFILE%" echo %CMDLINE%
>>"%HISTFILE%" echo pause

echo Config salva em: %HISTFILE%
echo.

%CMDLINE%

pause
