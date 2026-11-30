#!/usr/bin/env bash
# Downloads (or resumes) the test assets into the app's data folder: the 16 GB-tier model
# and Wikipedia Top 100.
set -euo pipefail

MODEL_DIR="$HOME/Library/Application Support/Almanac/models/qwen3.5-9b@8b2b98c00a6b"
LIB="$HOME/Library/Application Support/Almanac/library"
REPO="mlx-community/Qwen3.5-9B-4bit"
REV="8b2b98c00a6b4d291155e4890773ca8f769aee53"

mkdir -p "$MODEL_DIR" "$LIB"

fetch() {
  local url="$1" dest="$2" expected="${3:-0}"
  if [[ -f "$dest" ]]; then
    local sz
    sz=$(stat -f%z "$dest")
    if (( expected == 0 || sz >= expected )); then
      echo "have $(basename "$dest") ($sz)"
      return 0
    fi
  fi
  echo "GET $(basename "$dest")…"
  curl -L --retry 50 --retry-delay 5 -C - -o "${dest}.partial" "$url"
  mv "${dest}.partial" "$dest"
  echo "OK $(basename "$dest") ($(stat -f%z "$dest"))"
}

fetch "https://mirror.download.kiwix.org/zim/wikipedia/wikipedia_en_100_full_2026-11.zim" \
  "$LIB/wikipedia_en_100_full_2026-11.zim" 360000000

for f in \
  config.json tokenizer.json tokenizer_config.json model.safetensors.index.json \
  chat_template.jinja vocab.json preprocessor_config.json processor_config.json \
  video_preprocessor_config.json \
  model-00001-of-00002.safetensors model-00002-of-00002.safetensors
do
  fetch "https://huggingface.co/$REPO/resolve/$REV/$f?download=true" "$MODEL_DIR/$f" 0
done

touch "$MODEL_DIR/.ready"
echo "Ready: $MODEL_DIR"
echo "Library: $LIB"
