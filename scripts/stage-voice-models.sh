#!/bin/bash
# 将本机已校验的离线语音模型（SenseVoice INT8 + X-ASR INT8 + 裁剪 CT-Transformer + Silero VAD，约 407 MB）
# 拷贝到指定目录（默认 ~/Library/NovaSquirrel/plugins/nova-voice-pack）供本机测试或打包。
set -euo pipefail
cd "$(dirname "$0")/.."
SRC="${NOVA_VOICE_SRC:-$PWD/../nova-eval/voice-lab/build/0.12/NovaVoice Lab.app/Contents/Resources/Engine}"
DST="${1:-$HOME/Library/NovaSquirrel/plugins/nova-voice-pack}"

for f in model.int8.onnx tokens.txt silero_vad.onnx punct-ct.slim.onnx route12.json near.json \
         x/encoder-480ms.int8.onnx x/decoder-480ms.onnx x/joiner-480ms.onnx x/cjk.txt; do
  [ -f "$SRC/$f" ] || { echo "缺少模型文件：$SRC/$f" >&2; exit 1; }
done

mkdir -p "$DST/x"
cp "$SRC"/{model.int8.onnx,tokens.txt,silero_vad.onnx,punct-ct.slim.onnx,route12.json,near.json} "$DST/"
cp "$SRC/x"/{encoder-480ms.int8.onnx,decoder-480ms.onnx,joiner-480ms.onnx,cjk.txt} "$DST/x/"
echo "已就绪语音模型包：$DST（$(du -sh "$DST" | cut -f1)）"
