@echo off
:: Gerado por qwen38.bat em 2026-08-28_07-17
:: Qwen3.8-27B-Q6_K | 2gpus ts 1.05,1.0 | ctx 262144 | np 1 | kv q8_0 | mtp n4 | temp 0.3 | com-visao | pensamento off | esforco n/a - pensamento off | tpl do-modelo
title Qwen3.8-27B-Q6_K - 262k q8_0 np1 mtp-n4 t03 low nothink 2gpus ts 1.05,1.0
set "CUDA_VISIBLE_DEVICES="
set "LLAMA_ARG_CHAT_TEMPLATE_KWARGS={"preserve_thinking":true,"reasoning_effort":"low"}"
llama-server -m "D:\models\empero-ai\Qwen3.8-27B-Ridge-GGUF\Qwen3.8-27B-Ridge-3.7bpw\Qwen3.8-27B-Ridge-3.7bpw.gguf" --mmproj "D:\models\empero-ai\Qwen3.8-27B-Ridge-GGUF\Qwen3.8-27B-Ridge-3.7bpw\mmproj-Qwen3.8-27B-BF16.gguf" --image-min-tokens 1024 --alias "Qwen3.8-27B-Q6_K" -c 262144 -ngl 99 -sm layer -ts 1.05,1.0 --cache-type-k q8_0 --cache-type-v q8_0 --spec-type draft-mtp --spec-draft-n-max 4 --flash-attn on -ub 1024 -t 8 -tb 8 -np 2 -n -1 --backend-sampling --temp 0.3 --top-p 0.95 --top-k 20 --min-p 0 --repeat-penalty 1 --no-context-shift --reasoning on --cache-ram 32768  --jinja --metrics --host 0.0.0.0 --port 1234 --cors-origins "http://192.168.18.223:1234"
pause