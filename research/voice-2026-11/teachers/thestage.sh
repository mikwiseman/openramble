#!/bin/bash
# TheStageAI's thewhisper-large-v3-turbo (CC BY 4.0, a fine-tune of Whisper large-v3-turbo)
# as a GGUF that transcribe-cli runs, through the fork's own convert-whisper.py, unedited.
#
#   ./thestage.sh
#
# 1. Fetch the Transformers files at a pinned commit (fetch.py checks SHA-256 and keeps the ledger).
# 2. The repository has vocab.json and merges.txt but no tokenizer.json, which the converter
#    reads. Transformers' WhisperTokenizerFast builds it from the repository's own files.
# 3. convert-whisper.py writes the F32 reference GGUF; transcribe-quantize makes Q8_0, the
#    precision every other teacher here runs at. The F32 files are deleted afterwards.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../train/env.sh"
repo=TheStageAI/thewhisper-large-v3-turbo
commit=2495b5a00a3bafe2f9320f99ca8913201f6a7b91
dir="$HOME/.openramble/voice/teachers/thewhisper-large-v3-turbo"
mkdir -p "$dir/hf"
for f in config.json generation_config.json preprocessor_config.json vocab.json merges.txt added_tokens.json \
         special_tokens_map.json tokenizer_config.json normalizer.json model.safetensors; do
  python3 "$here/fetch.py" "$repo" "$commit" "$f" thewhisper-large-v3-turbo/hf
done
"$TRAIN_PY" -I -c "
import sys
from transformers import WhisperTokenizerFast
d = sys.argv[1]
tok = WhisperTokenizerFast.from_pretrained(d, local_files_only=True)
tok.backend_tokenizer.save(d + '/tokenizer.json')
print('tokenizer.json:', len(tok), 'tokens')
" "$dir/hf"
"$TRAIN_PY" "$TCPP_FORK/scripts/convert-whisper.py" "$dir/hf" "$dir/thewhisper-large-v3-turbo-F32.gguf" \
  --repo-id "$repo" --variant whisper-large-v3-turbo
"$TCPP_BUILD/bin/transcribe-quantize" "$dir/thewhisper-large-v3-turbo-F32.gguf" \
  "$dir/thewhisper-large-v3-turbo-Q8_0.gguf" --quant Q8_0
shasum -a 256 "$dir/thewhisper-large-v3-turbo-Q8_0.gguf"
rm "$dir/thewhisper-large-v3-turbo-F32.gguf"
