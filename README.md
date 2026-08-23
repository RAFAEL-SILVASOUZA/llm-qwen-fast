# llm — launchers do llama-server para Qwen3.8-27B

Scripts de bancada para subir o `llama-server` (llama.cpp) com o
**Qwen3.8-27B** nesta máquina: duas GPUs (RTX 3090 Ti + RTX 3090), Windows 11
e uma distro Ubuntu no WSL2. Cada launcher faz uma sequência de menus, valida
a combinação escolhida contra o que já foi **medido** aqui e sobe o servidor em
`0.0.0.0:1234`.

Não é um projeto genérico: caminhos, índices de GPU, faixa de IP e limites de
VRAM são desta máquina. Para usar em outra, veja [Adaptando](#adaptando-para-outra-máquina).

## Arquivos

| Arquivo | O que é |
|---|---|
| `qwen38.bat` | Launcher no **Windows nativo**. Lê os GGUF de `D:\models`. |
| `qwen38.sh` | Mesmo launcher, porta para **Ubuntu/WSL2**. Lê os GGUF de `/mnt/d`. |
| `README-ubuntu.md` | Como o ambiente WSL foi montado (CUDA, build do llama.cpp) e como a rede foi resolvida. |
| `templates/qwen3.8-claude-code.jinja` | Template de chat tolerante, para o Claude Code. Ver [Template de chat](#template-de-chat). |
| `wsl-mirrored-setup.ps1` | Põe o WSL em `networkingMode=mirrored` + regra de firewall. Admin, uma vez. |
| `wsl-portproxy-1234.ps1` | **Obsoleto.** Abordagem antiga (`netsh portproxy`). Não rodar. |
| `wsl-portproxy-install-task.ps1` | **Obsoleto.** Tarefa de logon do portproxy. Não rodar. |
| `history/` | Gerado. Um script por execução, pronto para repetir a config sem passar pelos menus. |

Os dois `wsl-portproxy-*.ps1` continuam no diretório só por histórico. Rodá-los
faz o IP Helper escutar em `0.0.0.0:1234` permanentemente, e aí o
`llama-server` do **Windows** morre no bind — antes de carregar o modelo, sem
nem citar o modelo no log. O porquê está em `README-ubuntu.md`.

## Uso

Windows:

```bat
D:\llm\qwen38.bat
```

Ubuntu/WSL2:

```bash
bash /mnt/d/llm/qwen38.sh
```

Nos dois casos o servidor sobe em `http://localhost:1234` e, pela LAN,
em `http://192.168.18.223:1234`. Não há API key — a exposição está limitada
por regra de firewall a `192.168.18.0/24`.

Os menus, em ordem: **modelo** (quant) → **visão** (mmproj) → **agentes** →
**contexto** → **cache KV** → **temperatura** → **MTP** → **esforço de
raciocínio** → **GPUs** → **template de chat**. No fim, uma validação recusa combinações que já foram
medidas como impossíveis (você pode insistir) e a linha de comando é salva em
`history/`. O arquivo salvo e o servidor que sobe usam o **mesmo** array de
argumentos, então não há como divergirem.

### Template de chat

O último menu escolhe qual template o `--jinja` usa:

- **[1] do modelo** — o que vem dentro do GGUF. Comportamento de sempre.
- **[2] Claude Code** — `templates/qwen3.8-claude-code.jinja`, entra na linha
  de comando como `--chat-template-file`.

Escolha [2] com o **Claude Code** ou qualquer proxy Anthropic → OpenAI. O
template do GGUF só aceita `system` nas primeiras posições da conversa;
qualquer `system` depois disso cai em

```
500 ... raise_exception('System message must be at the beginning.')
Retrying in 1s · attempt 4/10
```

O Claude Code injeta um *system-reminder* no **meio** da conversa a cada turno,
então o erro é determinístico e o retry nunca passa — a mensagem continua lá no
request seguinte. Não há o que ajustar no cliente: quem recusa é o template.

A cópia troca 4 `raise_exception` por um caminho de fallback (`system` fora do
início vira um turno `system` inline; role e bloco de conteúdo desconhecidos
não derrubam mais o request). Fora isso é o mesmo arquivo — conferido: para uma
conversa que o original já aceitava, com e sem tools, a saída é byte a byte
idêntica. Os `raise` de `tool_call` ficaram de propósito; ali um fallback
produziria uma chamada de ferramenta errada em silêncio, que é pior que um 500.

Para conferir o render sem gastar geração, com o servidor no ar:

```bash
curl -s http://localhost:1234/apply-template -H "Content-Type: application/json" -d @body.json
```

O template embutido no GGUF, se precisar regerar a cópia depois de trocar de
modelo, sai em `chat_template` de `curl -s http://localhost:1234/props`.

### Repetir uma config

```bash
bash history/qwen38_2026-08-18_13-26.sh    # ou o .bat equivalente
```

## O que foi medido

Números desta máquina, build **b10356** do llama.cpp (commit `0666ad2`). Os
detalhes, com as ressalvas de cada medição, estão nos cabeçalhos dos próprios
scripts — vale ler antes de mudar qualquer flag.

**A variável que domina tudo é o aceite de draft do MTP.** Ele oscilou de 0,47
a 0,98 entre rodadas, movendo a geração de 31 para 74 tok/s. Isso é maior que
sistema operacional, quantização e topologia de GPU somados. Só compare
medições com aceite parecido — o número sai em toda linha `draft acceptance`
do log.

Efeitos isolados, do maior para o menor:

| Ajuste | Efeito |
|---|---|
| `--temp 0.3` em vez de `1.0` | **+55%** de geração (2 modelos, mesma magnitude) |
| 1 GPU em vez de 2 | +20% (prompt curto) a **+37%** (prompt de 59k) |
| `--spec-draft-n-max 4` em vez de 3, com carga real de agente | +11% |
| Windows nativo em vez de WSL2 | +6 a 8% |
| Q4 em vez de Q6_K | +7% |
| KV `q8_0` em vez de `f16` | −6% (mas metade da VRAM) |

Duas armadilhas que custam caro:

- **Ligar MTP dobra o custo de KV.** Ele cria um segundo contexto com o mesmo
  `n_ctx`. Em 131k você escolhe: ou MTP, ou mmproj — não cabem os dois numa
  placa. O custo é o mesmo em qualquer `n-max`.
- **2 GPUs somam VRAM, não velocidade.** Se couber numa placa, use uma. Para
  dois agentes, dois servidores em portas diferentes (um por GPU) rendem ~44
  tok/s cada, contra ~25 de um servidor `-np 2`.

O que cabe em **1 GPU** (24.564 MiB) com UD-Q4_K_XL:

| ctx | KV | MTP | mmproj | resultado |
|---|---|---|---|---|
| 64k | f16 | n2 | sim | OK |
| 96k | q8_0 | n2 | sim | OK |
| 131k | q8_0 | n2 | não | OK |
| 131k | q8_0 | off | sim | OK |
| 131k | q8_0 | n2 | sim | CRASH |
| 262k | qualquer | | | só com 2 GPUs |

Degradação por contexto (Q6_K, n3, temp 0.3, carga real, 2 GPUs):
~53 ms fixos por passo + 0,29 ms por 1000 tokens de contexto — ~69 tok/s aos
10k, ~40 aos 118k, extrapolando para ~25 aos 262k. Se as sessões passam de
100k, reiniciar o contexto rende mais que qualquer flag.

Não funciona nesta build: `-sm row` (*device CUDA0 does not support split
buffers*) e `--spec-draft-n-max 6` (trava). `--backend-sampling` é no-op com
grammar — o llama.cpp o desliga sozinho, e todo cliente de agente usa grammar.

## Índices de GPU

`CUDA_VISIBLE_DEVICES` e `-ts` seguem a ordem do **CUDA**, que nesta máquina é
o **inverso** da do `nvidia-smi`:

| | índice 0 | índice 1 |
|---|---|---|
| CUDA / ggml (a que conta) | **3090 Ti** (24.563 MiB) | 3090 (24.575 MiB) |
| `nvidia-smi` (ordem PCI) | 3090 (bus 01) | 3090 Ti (bus 04) |

Para reconferir depois de trocar placa ou driver:

```bash
~/llama.cpp/build/bin/llama-server --list-devices
```

Os valores vivem em `GPU_TI`/`GPU_NONTI` no topo do `.sh`; ele confere os nomes
no arranque e avisa se não bater.

## Rede

Depois de `wsl-mirrored-setup.ps1` (uma vez, como Administrador), o
`%USERPROFILE%\.wslconfig` fica com `networkingMode=mirrored` e
`hostAddressLoopback=true`. Isso é persistente: **depois de reiniciar o Windows
não há nada a reapontar** — só subir o servidor de novo, que não sobe sozinho.

`hostAddressLoopback` precisa ficar na seção `[experimental]`; em `[wsl2]` o
WSL rejeita com "Chave desconhecida", e sem ele o host não alcança a VM pelo
próprio IP.

Para reverter: `.\wsl-mirrored-setup.ps1 -Remove`.

## Adaptando para outra máquina

O mínimo a mexer:

- `BASE` (topo dos dois launchers) — onde estão os GGUF.
- `LLAMA_SERVER` (no `.sh`) — onde está o binário compilado.
- `GPU_TI` / `GPU_NONTI` — rode `--list-devices` e ajuste.
- `--cors-origins` e o IP da LAN, no fim dos launchers.
- `-AllowFrom` em `wsl-mirrored-setup.ps1` — a faixa da sua rede.

E leia os limites de VRAM como o que são: medidos com **estas** placas e
**este** quant. Em outra configuração eles mudam, e a validação dos scripts
passa a avisar sobre a coisa errada.
