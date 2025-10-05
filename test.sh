#!/bin/bash

INPUT_MP3="input/The server-side rendering equivalent for LLM inference workloads.mp3"
INPUT_MP4="${INPUT_MP3%.mp3}.mp4"

# Create a dummy MP4 file with a black screen
ffmpeg -y -f lavfi -i "color=c=black:s=640x480:r=30" -i "$INPUT_MP3" -c:v libx264 -c:a aac -shortest "$INPUT_MP4"

uv run open-dubbing \
    --target_language jpn \
    ${HUGGING_FACE_TOKEN:+--hugging_face_token $HUGGING_FACE_TOKEN} \
    --tts coqui \
    --stt faster-whisper \
    --vad \
    --translator nllb \
    --device cuda \
    --device_pyannote cuda \
    --cpu_threads 8 \
    --nllb_model nllb-200-1.3B \
    --whisper_model large-v3 \
    --input_file "$INPUT_MP4" \
    --output_directory output/ \
    --log_level DEBUG \
    --original_subtitles \
    --dubbed_subtitles
    # --nllb_model nllb-200-3.3B \ # 17GB VRAM
