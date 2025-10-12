#!/usr/bin/env bash
set -euo pipefail

INPUT_DIR=${INPUT_DIR:-input}
OUTPUT_DIR=${OUTPUT_DIR:-output}
TMP_DIR=${TMP_DIR:-tmp}
TMP_INPUT_ROOT="${TMP_DIR}/input"
TMP_OUTPUT_ROOT="${TMP_DIR}/output"

log() {
  local timestamp
  timestamp=$(date '+%Y-%m-%d %H:%M:%S')
  echo "[$timestamp] $*"
}

require_command() {
  if ! command -v "$1" >/dev/null 2>&1; then
    log "Required command '$1' not found in PATH."
    exit 1
  fi
}

sanitize_for_tmp() {
  local raw="$1"
  local sanitized
  sanitized=$(printf '%s' "$raw" | tr -cs '[:alnum:]._-' '_' | tr -s '_')
  sanitized=${sanitized##_}
  sanitized=${sanitized%%_}
  if [ -z "$sanitized" ]; then
    local hash
    hash=$(printf '%s' "$raw" | md5sum | cut -d' ' -f1)
    sanitized="file_${hash:0:8}"
  fi
  printf '%s' "$sanitized"
}

mkdir -p "$INPUT_DIR" "$OUTPUT_DIR" "$TMP_INPUT_ROOT" "$TMP_OUTPUT_ROOT"

require_command "uv"
require_command "ffmpeg"

open_dubbing_args=(
  --target_language jpn
)

if [ -n "${HUGGING_FACE_TOKEN:-}" ]; then
  open_dubbing_args+=("--hugging_face_token" "$HUGGING_FACE_TOKEN")
fi

open_dubbing_args+=(
  --tts coqui
  --stt faster-whisper
  --vad
  --translator nllb
  --device cuda
  --device_pyannote cuda
  --cpu_threads 8
  --nllb_model nllb-200-1.3B
  --whisper_model large-v3
  --log_level "${OPEN_DUBBING_LOG_LEVEL:-DEBUG}"
  --original_subtitles
  --dubbed_subtitles
)

extra_args=()
if [ -n "${OPEN_DUBBING_EXTRA_ARGS:-}" ]; then
  # shellcheck disable=SC2206
  read -r -a extra_args <<< "${OPEN_DUBBING_EXTRA_ARGS}"
  open_dubbing_args+=("${extra_args[@]}")
fi

processed_inputs=0

declare -a input_files=()
if mapfile -d '' -t input_files < <(find "$INPUT_DIR" -maxdepth 1 -type f \( -iname '*.mp3' -o -iname '*.mp4' \) -print0 | sort -z); then
  if ((${#input_files[@]} > 0)); then
    log "Found ${#input_files[@]} input file(s):"
    for input_path in "${input_files[@]}"; do
      log " - $input_path"
    done
  fi
fi

for input_path in "${input_files[@]}"; do
  filename=$(basename "$input_path")
  base="${filename%.*}"
  extension="${filename##*.}"
  lower_ext="${extension,,}"
  safe_base=$(sanitize_for_tmp "$base")
  final_dir="${OUTPUT_DIR}/${base}"

  declare -A rename_map=(
    ["dubbed_audio_jpn.mp3"]="${base}.mp3"
    ["dubbed_video_jpn.mp4"]="${base}.mp4"
    ["eng.srt"]="${base}_eng.srt"
    ["jpn.srt"]="${base}_jpn.srt"
  )

  expected_outputs=()
  for dest_name in "${rename_map[@]}"; do
    expected_outputs+=("${final_dir}/${dest_name}")
  done

  already_done=true
  for expected in "${expected_outputs[@]}"; do
    if [ ! -f "$expected" ]; then
      already_done=false
      break
    fi
  done

  if [ "$already_done" = true ]; then
    continue
  fi

  # エラー処理フラグとエラーメッセージ
  processing_success=true
  error_message=""

  work_input_dir="${TMP_INPUT_ROOT}/${safe_base}"
  work_output_dir="${TMP_OUTPUT_ROOT}/${safe_base}"
  rm -rf "$work_input_dir" "$work_output_dir"
  mkdir -p "$work_input_dir" "$work_output_dir"

  processing_input="${work_input_dir}/${safe_base}.mp4"

  # ファイル形式に応じた処理
  case "$lower_ext" in
    mp3)
      log "Converting '${filename}' (mp3) to temporary mp4."
      if ! ffmpeg -y -hide_banner -loglevel warning -stats \
        -f lavfi -i "color=c=black:s=640x480:r=30" \
        -i "$input_path" \
        -c:v libx264 -c:a aac -shortest "$processing_input"; then
        processing_success=false
        error_message="Conversion failed for '${filename}'."
      fi
      ;;
    mp4)
      log "Copying '${filename}' to temporary working directory."
      if ! cp -f -- "$input_path" "$processing_input"; then
        processing_success=false
        error_message="Copy failed for '${filename}'."
      fi
      ;;
    *)
      processing_success=false
      error_message="Skipping unsupported file '${filename}'."
      ;;
  esac

  # open-dubbingの実行
  if [ "$processing_success" = true ]; then
    log "Start processing '${filename}'."
    
    if ! uv run open-dubbing \
      "${open_dubbing_args[@]}" \
      --input_file "$processing_input" \
      --output_directory "$work_output_dir"; then
      processing_success=false
      error_message="open-dubbing failed for '${filename}'."
    fi
  fi

  # 出力ファイルの移動
  if [ "$processing_success" = true ]; then
    mkdir -p "$final_dir"

    for src_name in "${!rename_map[@]}"; do
      src_path="${work_output_dir}/${src_name}"
      dest_path="${final_dir}/${rename_map[$src_name]}"
      if [ -f "$src_path" ]; then
        mv -f -- "$src_path" "$dest_path"
      else
        log "Warning: '${src_name}' not found for '${filename}'."
      fi
    done
  fi

  # エラー処理とクリーンアップ
  if [ "$processing_success" = false ]; then
    log "$error_message"
    rm -rf "$work_input_dir" "$work_output_dir"
    continue
  fi

  # 正常終了時のクリーンアップ
  rm -rf "$work_input_dir" "$work_output_dir"
  
  log "Finished processing '${filename}'."
  processed_inputs=$((processed_inputs + 1))

done

if ((${#input_files[@]} == 0)); then
  log "No mp3/mp4 files found in '${INPUT_DIR}'."
elif [ "$processed_inputs" -eq 0 ]; then
  log "All mp3/mp4 files in '${INPUT_DIR}' already processed."
else
  log "Processed ${processed_inputs} file(s)."
fi
