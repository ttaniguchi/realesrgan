#!/bin/bash

# ===================================
# Real-ESRGAN AI超解像スクリプト
# realesrgan直下の.mp4をアップスケールしてoutputへ
# ※ realesrgan-ncnn-vulkan（画像スクリプト同様）をフォルダ一括処理で使用
# ===================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INPUT_DIR="$SCRIPT_DIR"
OUTPUT_DIR="$SCRIPT_DIR/output"
TEMP_DIR="$SCRIPT_DIR/temp"

# Real-ESRGANのパス（同ディレクトリ内の Vulkan/GPU 版を優先）
REALESRGAN_DIR="$SCRIPT_DIR"
REALESRGAN_BIN="$REALESRGAN_DIR/realesrgan-ncnn-vulkan"
MODEL_DIR="$REALESRGAN_DIR/models"

# フォールバック: DiffusionBee（realesrgan-ncnn-vulkan が無い場合）
if [ ! -f "$REALESRGAN_BIN" ]; then
    REALESRGAN_BIN="/Applications/DiffusionBee.app/Contents/Resources/core/realesrgan_ncnn_macos"
    MODEL_DIR="/Applications/DiffusionBee.app/Contents/Resources/core/models"
    MODEL="realesrgan-x4plus-anime"
    SCALE=4
    USE_DIFFUSIONBEE=1
else
    USE_DIFFUSIONBEE=0
    MODEL="realesr-animevideov3"  # 動画向け軽量モデル
    SCALE=2   # 4倍にしたい場合は SCALE=4 に変更（やや重くなる）
fi

# スレッド数（load:proc:save）ncnn-vulkan のみ
THREAD_OPT="2:4:2"

# 色付きログ出力
log_info() { echo -e "\033[36m[INFO]\033[0m $1"; }
log_success() { echo -e "\033[32m[SUCCESS]\033[0m $1"; }
log_error() { echo -e "\033[31m[ERROR]\033[0m $1"; }
log_warn() { echo -e "\033[33m[WARN]\033[0m $1"; }
log_progress() { echo -e "\033[35m[PROGRESS]\033[0m $1"; }

# 必要なコマンドの確認
check_commands() {
    local missing=0
    
    if ! command -v ffmpeg &> /dev/null; then
        log_error "ffmpegがインストールされていません"
        log_info "インストール: brew install ffmpeg"
        missing=1
    fi
    
    if [ ! -f "$REALESRGAN_BIN" ]; then
        log_error "Real-ESRGANが見つかりません"
        log_info "以下いずれかを用意してください:"
        log_info "  1. realesrgan-ncnn-vulkan-20220424-macos 内に realesrgan-ncnn-vulkan を配置"
        log_info "  2. DiffusionBee をインストール: https://diffusionbee.com/"
        missing=1
    elif [ $USE_DIFFUSIONBEE -eq 0 ] && [ ! -x "$REALESRGAN_BIN" ]; then
        log_info "実行権限を付与: $REALESRGAN_BIN"
        chmod +x "$REALESRGAN_BIN"
    fi
    
    if [ $missing -eq 1 ]; then
        exit 1
    fi
}

# クリーンアップ関数
cleanup() {
    if [ -d "$TEMP_DIR" ]; then
        log_info "一時ファイルを削除中..."
        rm -rf "$TEMP_DIR"
    fi
}

# Ctrl+Cでも一時ファイルを削除
trap cleanup EXIT

# 経過時間をフォーマット
format_time() {
    local seconds=$1
    local hours=$((seconds / 3600))
    local minutes=$(((seconds % 3600) / 60))
    local secs=$((seconds % 60))
    
    if [ $hours -gt 0 ]; then
        printf "%d時間%d分%d秒" $hours $minutes $secs
    elif [ $minutes -gt 0 ]; then
        printf "%d分%d秒" $minutes $secs
    else
        printf "%d秒" $secs
    fi
}

# 動画を処理する関数
process_video() {
    local INPUT_FILE="$1"
    local FILENAME=$(basename "$INPUT_FILE")
    local BASENAME="${FILENAME%.mp4}"
    local OUTPUT_FILE="$OUTPUT_DIR/${BASENAME}_${SCALE}x.mp4"
    
    # 動画ごとの一時ディレクトリ
    local FRAMES_DIR="$TEMP_DIR/${BASENAME}_frames"
    local UPSCALED_DIR="$TEMP_DIR/${BASENAME}_upscaled"
    local AUDIO_FILE="$TEMP_DIR/${BASENAME}_audio.aac"
    
    mkdir -p "$FRAMES_DIR" "$UPSCALED_DIR"
    
    log_info "処理中: $FILENAME"
    
    # Step 1: フレームレートを取得
    log_info "[1/5] 動画情報を取得中..."
    local FPS=$(ffprobe -v error -select_streams v:0 -show_entries stream=r_frame_rate -of default=noprint_wrappers=1:nokey=1 "$INPUT_FILE" | bc -l | xargs printf "%.2f")
    log_info "フレームレート: ${FPS}fps"
    
    # Step 2: フレーム抽出
    log_info "[2/5] フレームを抽出中..."
    if ! ffmpeg -i "$INPUT_FILE" -qscale:v 2 "$FRAMES_DIR/frame_%08d.png" -y 2>/dev/null; then
        log_error "フレーム抽出に失敗"
        return 1
    fi
    local FRAME_COUNT=$(ls -1 "$FRAMES_DIR"/*.png 2>/dev/null | wc -l | tr -d ' ')
    log_success "抽出完了: ${FRAME_COUNT}フレーム"
    
    # Step 3: 音声抽出
    log_info "[3/5] 音声を抽出中..."
    ffmpeg -i "$INPUT_FILE" -vn -acodec copy "$AUDIO_FILE" -y 2>/dev/null
    local HAS_AUDIO=$?
    if [ $HAS_AUDIO -eq 0 ] && [ -f "$AUDIO_FILE" ]; then
        log_success "音声抽出完了"
    else
        log_warn "音声トラックなし（または抽出失敗）"
        HAS_AUDIO=1
    fi
    
    # Step 4: Real-ESRGANで超解像（フォルダ一括処理 or 1枚ずつ）
    log_info "[4/5] AI超解像処理中..."
    log_info "ファイル: $FILENAME | 総フレーム数: $FRAME_COUNT"
    
    local STEP4_START=$(date +%s)
    
    if [ $USE_DIFFUSIONBEE -eq 1 ]; then
        # DiffusionBee: 1フレームずつ（オプション互換性のため）
        local CURRENT=0
        for FRAME_FILE in "$FRAMES_DIR"/*.png; do
            ((CURRENT++))
            local FRAME_NAME=$(basename "$FRAME_FILE")
            printf "\r\033[K\033[35m[PROGRESS]\033[0m フレーム: %d/%d" "$CURRENT" "$FRAME_COUNT"
            if ! "$REALESRGAN_BIN" -i "$FRAME_FILE" -o "$UPSCALED_DIR/$FRAME_NAME" \
                -m "$MODEL_DIR" -n "$MODEL" -s "$SCALE" -f png 2>/dev/null; then
                echo ""
                log_error "Real-ESRGAN処理に失敗: $FRAME_NAME"
                return 1
            fi
        done
        local OUTPUT_EXT="png"
    else
        # realesrgan-ncnn-vulkan: フォルダ一括処理（高速）
        mkdir -p "$UPSCALED_DIR"
        if ! "$REALESRGAN_BIN" \
            -i "$FRAMES_DIR" \
            -o "$UPSCALED_DIR" \
            -m "$MODEL_DIR" \
            -n "$MODEL" \
            -s "$SCALE" \
            -f jpg \
            -j $THREAD_OPT 2>/dev/null; then
            log_error "Real-ESRGAN処理に失敗"
            return 1
        fi
        local OUTPUT_EXT="jpg"
    fi
    
    echo ""
    local STEP4_END=$(date +%s)
    local STEP4_ELAPSED=$((STEP4_END - STEP4_START))
    log_success "超解像完了 (処理時間: $(format_time $STEP4_ELAPSED))"
    
    # Step 5: 動画に再結合
    log_info "[5/5] 動画を再結合中..."
    local FRAME_PATTERN="$UPSCALED_DIR/frame_%08d.$OUTPUT_EXT"
    if [ $HAS_AUDIO -eq 0 ] && [ -f "$AUDIO_FILE" ]; then
        if ! ffmpeg -framerate "$FPS" -i "$FRAME_PATTERN" \
            -i "$AUDIO_FILE" \
            -c:v libx264 -preset medium -crf 18 \
            -c:a aac -b:a 192k \
            -pix_fmt yuv420p \
            -y "$OUTPUT_FILE" 2>/dev/null; then
            log_error "動画結合に失敗"
            return 1
        fi
    else
        if ! ffmpeg -framerate "$FPS" -i "$FRAME_PATTERN" \
            -c:v libx264 -preset medium -crf 18 \
            -pix_fmt yuv420p \
            -y "$OUTPUT_FILE" 2>/dev/null; then
            log_error "動画結合に失敗"
            return 1
        fi
    fi
    
    log_success "完了: ${BASENAME}_${SCALE}x.mp4 ✨"
    
    # 一時データ削除
    rm -rf "$FRAMES_DIR" "$UPSCALED_DIR" "$AUDIO_FILE"
    
    return 0
}

# ===================
# メイン処理
# ===================

check_commands

# realesrgan直下の.mp4存在確認

# outputディレクトリ作成
mkdir -p "$OUTPUT_DIR" "$TEMP_DIR"

# .mp4ファイルをカウント
MP4_COUNT=$(find "$INPUT_DIR" -maxdepth 1 -name "*.mp4" | wc -l | tr -d ' ')

if [ "$MP4_COUNT" -eq 0 ]; then
    log_error "realesrgan直下に.mp4ファイルがありません"
    exit 1
fi

echo ""
log_info "===== 設定 ====="
log_info "エンジン: $([ $USE_DIFFUSIONBEE -eq 1 ] && echo 'DiffusionBee' || echo 'realesrgan-ncnn-vulkan (GPU)')"
log_info "処理対象: ${MP4_COUNT}ファイル"
log_info "モデル: $MODEL"
log_info "スケール: ${SCALE}倍"

# 処理カウンター
PROCESSED=0
FAILED=0

# 処理開始時間
START_TIME=$(date +%s)

# realesrgan直下の.mp4ファイルを処理
FILE_NUM=0
for INPUT_FILE in "$INPUT_DIR"/*.mp4; do
    ((FILE_NUM++))
    echo ""
    log_info "========================================="
    log_info "ファイル $FILE_NUM / $MP4_COUNT"
    log_info "========================================="
    
    if process_video "$INPUT_FILE"; then
        ((PROCESSED++))
        log_success "✅ ファイル $FILE_NUM 完了！次へ進みます..."
    else
        ((FAILED++))
        log_error "❌ ファイル $FILE_NUM 失敗"
    fi
done

# 処理終了時間
END_TIME=$(date +%s)
ELAPSED=$((END_TIME - START_TIME))

echo ""
log_info "===== 処理結果 ====="
log_success "成功: ${PROCESSED}ファイル"
if [ "$FAILED" -gt 0 ]; then
    log_error "失敗: ${FAILED}ファイル"
fi
log_info "総処理時間: $(format_time $ELAPSED)"
