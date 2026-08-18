# llama-server no Ubuntu (WSL2) — setup do qwen38.sh

`qwen38.sh` é a porta Linux de `qwen38.bat`. Roda dentro da distro **Ubuntu**
do WSL2, lendo os GGUF direto de `/mnt/d` (nenhuma cópia).

```bash
bash /mnt/d/llm/qwen38.sh
```

O servidor sobe em `0.0.0.0:1234`. Do Windows, acesse `http://localhost:1234`
— o WSL2 encaminha localhost automaticamente.

## Acesso pela LAN — `networkingMode=mirrored`

`--host 0.0.0.0` **não** é suficiente sozinho. No modo NAT (o padrão do WSL2),
o bind acontece dentro da VM, numa rede privada, e o Windows só encaminha o
localhost.

A configuração em uso é **mirrored**: o WSL passa a partilhar as interfaces do
host. Foi aplicada por `wsl-mirrored-setup.ps1` (Administrador, uma vez), que
escreve o `%USERPROFILE%\.wslconfig`:

```ini
[wsl2]
networkingMode=mirrored

[experimental]
hostAddressLoopback=true
```

`hostAddressLoopback` fica em `[experimental]` — na seção `[wsl2]` o WSL
rejeita com "Chave desconhecida". Sem ele o host não alcança a VM pelo próprio
IP: `127.0.0.1:1234` responde e `192.168.18.223:1234` dá timeout.

Verificado nesta máquina, com o servidor do Ubuntu no ar:

| Endereço | Resultado |
|---|---|
| `127.0.0.1:1234` | HTTP 200 |
| `192.168.18.223:1234` | HTTP 200 |

Confirmação a partir de **outro aparelho** da LAN não foi feita — teste no
celular se precisar de certeza.

### Por que não portproxy

A abordagem anterior (`netsh portproxy` + tarefa de logon) funcionava, mas
tinha um efeito colateral sério: deixava o serviço IP Helper (`svchost`) à
escuta em `0.0.0.0:1234` **permanentemente**. Quando o `llama-server` do
**Windows** tentava o mesmo bind, ele morria — e morria **antes de carregar o
modelo**, porque em `server.cpp` o `ctx_http.start()` (linha ~410) vem antes
do `load_model` (linha ~452). O sintoma era o servidor sumir logo após o
banner inicial, sem uma linha sequer sobre o modelo.

Em mirrored não existe listener permanente: cada sistema faz o bind quando é a
sua vez. Os scripts `wsl-portproxy-1234.ps1` e `wsl-portproxy-install-task.ps1`
continuam no diretório, mas estão **obsoletos** — não os rode, ou o conflito
volta.

Para reverter tudo: `wsl-mirrored-setup.ps1 -Remove`.

### Depois de reiniciar o Windows

**Rede:** nada a fazer. O `.wslconfig` é persistente e não há IP para
reapontar — foi essa a razão de trocar.

**Servidor:** esse **não** sobe sozinho. Rode de novo:

```bash
wsl -d Ubuntu -- bash /mnt/d/llm/qwen38.sh
```

Ou, para repetir uma config sem passar pelos menus, execute direto o `.sh`
correspondente de `history/`.

### Se a porta 1234 recusar o bind

Sintoma: o `llama-server` morre logo após o banner, sem mencionar o modelo.
Veja quem está a segurar a porta:

```powershell
Get-NetTCPConnection -LocalPort 1234 -State Listen
netsh interface portproxy show v4tov4   # deve estar vazio
```

### Nota de exposição

A Wi-Fi desta máquina está categorizada como **`Public`**, e o servidor sobe
com `--agent` — o próprio log avisa `MCP proxy (experimental)`,
`built-in tools (experimental)`, `do not expose the server to untrusted
environments`. Não há API key. Por isso a regra de firewall é restrita a
`192.168.18.0/24`: resolve a LAN de casa e não acompanha o notebook para
redes públicas. Se a sua faixa mudar, ajuste o parâmetro `-AllowFrom`.

Vale considerar também marcar a Wi-Fi de casa como `Private` e/ou subir o
servidor com `--api-key`.

## Como este ambiente foi montado

### 1. Ferramentas de build

```bash
sudo apt-get update
sudo apt-get install -y --no-install-recommends \
  build-essential cmake git ccache pkg-config \
  curl wget ca-certificates libcurl4-openssl-dev
```

### 2. CUDA Toolkit

Use o repositório **`wsl-ubuntu`**, não o `ubuntu2404`. A diferença importa:
o `wsl-ubuntu` não traz os pacotes de driver. No WSL o driver vem do Windows
(`nvidia-smi` já funciona antes de instalar qualquer coisa) e instalar o
driver Linux por cima o quebra.

```bash
cd /tmp
wget https://developer.download.nvidia.com/compute/cuda/repos/wsl-ubuntu/x86_64/cuda-keyring_1.1-1_all.deb
sudo dpkg -i cuda-keyring_1.1-1_all.deb
sudo apt-get update
sudo apt-get install -y --no-install-recommends cuda-toolkit-13-3
```

`cuda-toolkit-13-3` — nunca o metapacote `cuda` nem `cuda-drivers`, que
arrastariam driver. A versão 13.3 casa com o `CUDA UMD Version: 13.3` que o
driver do Windows reporta.

### 3. Clonar, fixando no mesmo commit do build Windows

```bash
git clone https://github.com/ggml-org/llama.cpp ~/llama.cpp
cd ~/llama.cpp
git checkout --detach 0666ad2b2b2452668733729e8b54234f5964643a   # b10356
```

O pin existe para que os números medidos nos comentários do `.bat` continuem
valendo. `master` pode mudar defaults (`-b`, `-kvu`, `--ctx-checkpoints`) ou o
comportamento do MTP.

### 4. Compilar

```bash
export PATH=/usr/local/cuda-13.3/bin:$PATH
cmake -S ~/llama.cpp -B ~/llama.cpp/build \
  -DCMAKE_BUILD_TYPE=Release \
  -DGGML_CUDA=ON \
  -DCMAKE_CUDA_ARCHITECTURES=86 \
  -DLLAMA_CURL=ON \
  -DLLAMA_BUILD_TESTS=OFF \
  -DLLAMA_BUILD_EXAMPLES=OFF
cmake --build ~/llama.cpp/build --target llama-server --parallel $(nproc)
```

Duas escolhas que não são gosto pessoal:

- **`CMAKE_CUDA_ARCHITECTURES=86` é obrigatório aqui.** 3090 e 3090 Ti são as
  duas GA102 (cc 8.6), então 86 cobre ambas. Mas o motivo forte é outro:
  deixando o llama.cpp escolher, ele detecta CUDA ≥ 12.8 e anexa
  `120a-real`/`121a-real` (Blackwell) — e o regex que valida esse sufixo `a`
  só foi corrigido no CMake ≥ 3.31.8. O Ubuntu 24.04 traz 3.28, e o configure
  falharia. Fixar em 86 contorna isso e corta o build de ~1 h para ~15 min.
- **`GGML_CUDA_FA_ALL_QUANTS` fica OFF.** O build padrão já instancia os
  kernels de flash-attn `f16-f16` e `q8_0-q8_0`, exatamente os dois pares de
  KV cache que o script oferece. Ligá-lo só inflaria a compilação.

Não é preciso instalar Node: `LLAMA_USE_PREBUILT_UI` já é `ON` por padrão, e
sem `npm` o CMake baixa o dist pré-compilado da Web UI para o b10356.

## Diferenças em relação ao `.bat`

1. **"Ambas as GPUs" faz `unset CUDA_VISIBLE_DEVICES`**, não `=""`. No Windows
   `set "VAR="` apaga a variável; em bash, exportar string vazia deixa-a
   definida e vazia, e o CUDA lê isso como *nenhum dispositivo visível* — daria
   um servidor 100% CPU, silenciosamente.
2. **O carimbo do history vem do `date`.** O `.bat` chamava o PowerShell só
   porque `%DATE%`/`%TIME%` dependem do locale do Windows.
3. **A linha de comando vive num array (`ARGS`)**, não numa string. O arquivo
   de history é gerado do mesmo array via `printf %q`, preservando a garantia
   do `.bat`: o que sobe é o que fica salvo.
4. **Os índices de GPU são medidos**, não presumidos. `nvidia-smi` ordena
   sempre por barramento PCI; o CUDA não. Nesta máquina as duas ordens são
   **opostas**:

   | | índice 0 | índice 1 |
   |---|---|---|
   | CUDA / ggml (a que conta) | **3090 Ti** (24563 MiB) | 3090 (24575 MiB) |
   | `nvidia-smi` (PCI) | 3090 (bus 01) | 3090 Ti (bus 04) |

   `CUDA_VISIBLE_DEVICES` e `-ts` seguem a linha de cima. Os valores estão em
   `GPU_TI`/`GPU_NONTI` no topo do script; para reconferir depois de trocar
   placa ou driver: `~/llama.cpp/build/bin/llama-server --list-devices`

## Desempenho

Prefill e geração acontecem na GPU e não mudam em relação ao Windows. O que
muda é o **primeiro load**: os GGUF vêm de `/mnt/d` via drvfs, mais lento que
NTFS nativo. Se incomodar, copie o quant para o ext4 do WSL e aponte `BASE`
para lá:

```bash
mkdir -p ~/models
cp -r /mnt/d/models/unsloth/Qwen3.8-27B-GGUF/Qwen3.8-27B-UD-Q4_K_XL ~/models/
```
