#!/usr/bin/env bash
# Ready-to-submit Hugging Face Jobs script for OpenRamble Voice (Parakeet TDT,
# Transformers backend) on the Hugging Face Open ASR Leaderboard.
#
# Copy this script into a clone of github.com/huggingface/open_asr_leaderboard
# under transformers/submit_jobs_openramble.sh (or run with OPEN_ASR_REPO=/path).
#
# Prerequisites:
#   1. HF account with paid Jobs credits (roughly $3 for all 9 short-form sets).
#   2. HF_TOKEN with WRITE access and a results Storage Bucket.
#   3. Model repo on HF with model.safetensors, config.json, tokenizer.json
#      pinned to an exact commit SHA.
#
# Usage:
#   DRY_RUN=1 bash benchmarks/leaderboards/hf-open-asr/submit_jobs.sh
#   HF_TOKEN=hf_... ORG_NAME=<org> RESULTS_BUCKET=<org>/asr_results \
#     MODEL_ID=mikwiseman/openramble-voice-v4 REVISION=<commit_sha> \
#     OPEN_ASR_REPO=/path/to/open_asr_leaderboard \
#     bash benchmarks/leaderboards/hf-open-asr/submit_jobs.sh

set -euo pipefail

DRY_RUN="${DRY_RUN:-0}"
SPACE="${SPACE:-hf-audio/open-asr-leaderboard-transformers}"
RESULTS_BUCKET="${RESULTS_BUCKET:-hf-audio/asr_leaderboard_h200}"
DEFAULT_DATASET_PATH="${DEFAULT_DATASET_PATH:-hf-audio/open-asr-leaderboard}"
FLAVOR="${FLAVOR:-h200}"
ORG_NAME="${ORG_NAME:-}"

# OpenRamble Voice uses the Parakeet TDT 0.6B v3 architecture and tokenizer, so
# processor and generation config come from NVIDIA's base checkpoint (matching
# PR #307 for moondream/parakeet-ultra).
PROCESSOR_ID="${PROCESSOR_ID:-nvidia/parakeet-tdt-0.6b-v3}"

# Default target model. Replace REVISION with the exact commit SHA before submitting.
MODEL_ID="${MODEL_ID:-mikwiseman/openramble-voice-v3}"
REVISION="${REVISION:-main}"
MODEL_FOLDER="${MODEL_ID//\//-}"

# Nine public evaluation sets matching open_asr_leaderboard's transformers/submit_jobs_parakeet_ultra.sh.
# Format: "dataset_label split batch_size [custom_dataset_repo]"
DATASET_CONFIGS=(
    "ami_cleaned test 32"
    "gigaspeech_cleaned test 32"
    "voxpopuli_cleaned_aa test 32"
    "earnings22_cleaned_aa_chunked test 32 ArtificialAnalysis/Earnings22-Cleaned-AA-chunked"
    "spgispeech test 32"
    "urgent2024 test 32"
    "urgent2024_clean test 32"
    "monsoon_en_in test 32 VoiceArena/Monsoon_en_IN_test"
    "voice_code_bench test 8 besimple-ai/voice-code-bench"
)

if [[ "${DRY_RUN}" != "1" ]]; then
    if [[ -z "${HF_TOKEN:-}" ]]; then
        echo "ERROR: HF_TOKEN is required when DRY_RUN=0." >&2
        exit 1
    fi
    if [[ "${REVISION}" == "main" ]]; then
        echo "ERROR: Pin REVISION to an exact 40-character Hugging Face commit SHA before submitting." >&2
        exit 1
    fi
    if [[ -z "${OPEN_ASR_REPO:-}" || ! -f "${OPEN_ASR_REPO}/scripts/submit_utils.sh" ]]; then
        echo "ERROR: Set OPEN_ASR_REPO to a local clone of github.com/huggingface/open_asr_leaderboard." >&2
        exit 1
    fi
    # shellcheck source=/dev/null
    source "${OPEN_ASR_REPO}/scripts/submit_utils.sh"
    LOCAL_SCRIPT_INJECT=$(local_script_inject "${OPEN_ASR_REPO}/transformers" run_eval.py)
    LOCAL_NORMALIZER_INJECT=$(local_normalizer_inject)
    filter_only_datasets
    vcb_init
else
    LOCAL_SCRIPT_INJECT=""
    LOCAL_NORMALIZER_INJECT=""
    echo "[DRY_RUN=1] Previewing Open ASR Leaderboard job commands (no jobs submitted)."
fi

echo "Model:          ${MODEL_ID} @ ${REVISION}"
echo "Processor:      ${PROCESSOR_ID}"
echo "Space / Flavor: ${SPACE} (${FLAVOR})"
echo "Results bucket: ${RESULTS_BUCKET}/${MODEL_FOLDER}"
echo ""

NAMESPACE_ARG=()
if [[ -n "${ORG_NAME}" ]]; then
    NAMESPACE_ARG=(--namespace "${ORG_NAME}")
fi

for cfg in "${DATASET_CONFIGS[@]}"; do
    read -r DATASET SPLIT EFFECTIVE_BATCH_SIZE DATASET_PATH <<< "${cfg}"
    if [[ -n "${ONLY_DATASETS:-}" ]] && [[ " ${ONLY_DATASETS} " != *" ${DATASET} "* ]]; then
        continue
    fi
    if [[ -n "${DATASET_PATH:-}" ]]; then
        DATASET_CONFIG=""
    else
        DATASET_PATH="${DEFAULT_DATASET_PATH}"
        DATASET_CONFIG="${DATASET}"
    fi

    JOB_CMD=(
        hf jobs run
        --flavor "${FLAVOR}"
        --timeout 8h
        --secrets "HF_TOKEN=***"
        "${NAMESPACE_ARG[@]}"
        --volume "hf://buckets/${RESULTS_BUCKET}:/results"
        "hf.co/spaces/${SPACE}"
        bash -c "PYTHONPATH=/app python run_eval.py --model_id=${MODEL_ID} --revision=${REVISION} --processor_id=${PROCESSOR_ID} --dataset_path=${DATASET_PATH} --dataset=${DATASET_CONFIG} --split=${SPLIT} --device=0 --batch_size=${EFFECTIVE_BATCH_SIZE} --max_eval_samples=-1 && mkdir -p /results/${MODEL_FOLDER} && cp results/*.jsonl /results/${MODEL_FOLDER}/"
    )

    if [[ "${DRY_RUN}" == "1" ]]; then
        printf 'DRY_RUN: '
        printf '%q ' "${JOB_CMD[@]}"
        printf '\n'
    else
        echo "Submitting job: model=${MODEL_ID} dataset=${DATASET} split=${SPLIT} batch_size=${EFFECTIVE_BATCH_SIZE}"
        hf jobs run \
            --flavor "${FLAVOR}" \
            --timeout 8h \
            --secrets "HF_TOKEN=${HF_TOKEN}" \
            "${NAMESPACE_ARG[@]}" \
            --volume "hf://buckets/${RESULTS_BUCKET}:/results" \
            "hf.co/spaces/${SPACE}" \
            bash -c "
                ${LOCAL_NORMALIZER_INJECT}
                ${LOCAL_SCRIPT_INJECT}
                PYTHONPATH=/app python run_eval.py \
                    --model_id=${MODEL_ID} \
                    --revision=${REVISION} \
                    --processor_id=${PROCESSOR_ID} \
                    --dataset_path=${DATASET_PATH} \
                    --dataset=${DATASET_CONFIG} \
                    --split=${SPLIT} \
                    --device=0 \
                    --batch_size=${EFFECTIVE_BATCH_SIZE} \
                    --max_eval_samples=-1 &&
                mkdir -p /results/${MODEL_FOLDER} &&
                cp results/*.jsonl /results/${MODEL_FOLDER}/
            " > /dev/null 2>&1 &
    fi
done

if [[ "${DRY_RUN}" == "1" ]]; then
    echo ""
    echo "Dry run complete: ${#DATASET_CONFIGS[@]} jobs validated."
    exit 0
fi

wait
echo "All jobs finished for ${MODEL_ID}."
sleep 10

mkdir -p "${OPEN_ASR_REPO}/results/${MODEL_FOLDER}"
RUN_RESULTS=$(python "${FETCH_RUN_RESULTS}" \
    --bucket "${RESULTS_BUCKET}" --model-folder "${MODEL_FOLDER}" \
    --local-dir "${OPEN_ASR_REPO}/results/${MODEL_FOLDER}" --since "${RUN_START}" \
    --expected "${#DATASET_CONFIGS[@]}")

PYTHONPATH="${OPEN_ASR_REPO}" python -c "
from normalizer.eval_utils import score_results
score_results('${RUN_RESULTS}', '${MODEL_ID}')
"
vcb_track_model "${MODEL_ID}" "${MODEL_FOLDER}"
vcb_grade
