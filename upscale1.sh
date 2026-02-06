#!/bin/bash

# RealESRGAN 画質向上処理 バッチ処理スクリプト
# 作成日: 2024年10月3日
# 用途: 現在ディレクトリの全画像ファイルを2倍アップスケール後、半分にリサイズ（等倍サイズで画質向上）

# カラー出力用の定義
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# ログ関数
log_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

log_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

log_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# スクリプト開始
log_info "RealESRGAN 画質向上処理 バッチ処理を開始します（2倍アップスケール → 半分にリサイズ）"

# 必要なファイルの存在確認
if [ ! -f "./realesrgan-ncnn-vulkan" ]; then
    log_error "realesrgan-ncnn-vulkan が見つかりません"
    exit 1
fi

# 実行権限の確認と付与
if [ ! -x "./realesrgan-ncnn-vulkan" ]; then
    log_warning "実行権限を付与します"
    chmod +x ./realesrgan-ncnn-vulkan
fi

# outputディレクトリの作成
if [ ! -d "output" ]; then
    log_info "outputディレクトリを作成します"
    mkdir -p output
fi

# 処理対象ファイルの検索
log_info "処理対象の画像ファイルを検索中..."

# jpg, jpeg, pngファイルを検索（大文字小文字区別なし）
files=()
for file in *.jpg *.jpeg *.png *.JPG *.JPEG *.PNG; do
    if [ -f "$file" ]; then
        files+=("$file")
    fi
done

if [ ${#files[@]} -eq 0 ]; then
    log_warning "処理対象の画像ファイルが見つかりません"
    exit 0
fi

log_info "処理対象ファイル数: ${#files[@]}個"

# 各ファイルを処理
processed_count=0
error_count=0

for file in "${files[@]}"; do
    # ファイル名から拡張子を取得
    filename=$(basename "$file")
    name_without_ext="${filename%.*}"
    extension="${filename##*.}"
    
    # 出力ファイル名の生成（rules.mdの命名規則に従う）
    # 形式: {元ファイル名}_x2.{YYYYMMDDhhmmss}.jpg
    timestamp=$(date +%Y%m%d%H%M%S)
    output_filename="${name_without_ext}_x1.${timestamp}.jpg"
    output_path="output/${output_filename}"
    
    log_info "処理中: $filename"
    log_info "出力先: $output_path"
    
    # RealESRGANで2倍アップスケール（画質向上）
    temp_upscaled="temp_upscaled_${output_filename}"
    if ./realesrgan-ncnn-vulkan -i "$file" -o "$temp_upscaled" -n realesr-animevideov3 -s 2 -f jpg; then
        log_info "アップスケール完了、半分にリサイズ中..."
        
        # 半分にリサイズ（元のサイズに戻す）
        temp_output="temp_${output_filename}"
        
        # ImageMagickでリサイズ
        if command -v convert >/dev/null 2>&1; then
            convert "$temp_upscaled" -resize 50% "$temp_output"
            rm "$temp_upscaled"
        # ImageMagickがない場合はsips（macOS標準）を使用
        elif command -v sips >/dev/null 2>&1; then
            # sipsで50%にリサイズ（-Z は最大サイズ指定なので、元のサイズの50%を計算）
            # まず元画像のサイズを取得
            original_width=$(sips -g pixelWidth "$file" 2>/dev/null | awk '/pixelWidth:/ {print $2}')
            original_height=$(sips -g pixelHeight "$file" 2>/dev/null | awk '/pixelHeight:/ {print $2}')
            if [ -n "$original_width" ] && [ -n "$original_height" ]; then
                # 元のサイズにリサイズ
                sips -z "$original_height" "$original_width" "$temp_upscaled" --out "$temp_output" >/dev/null 2>&1
            else
                # サイズ取得に失敗した場合は50%にリサイズ
                sips -Z 50 "$temp_upscaled" --out "$temp_output" >/dev/null 2>&1
            fi
            rm "$temp_upscaled"
        else
            log_error "リサイズツール（ImageMagick または sips）が見つかりません"
            rm "$temp_upscaled"
            log_error "失敗: $filename"
            ((error_count++))
            echo "----------------------------------------"
            continue
        fi
        
        # ファイルサイズを5MB以下に調整
        file_size=$(stat -f%z "$temp_output" 2>/dev/null || stat -c%s "$temp_output" 2>/dev/null)
        max_size=5242880  # 5MB in bytes
        
        if [ "$file_size" -gt "$max_size" ]; then
            log_info "ファイルサイズ調整中: $(($file_size / 1024 / 1024))MB → 5MB以下"
            # ImageMagickで品質調整
            if command -v convert >/dev/null 2>&1; then
                convert "$temp_output" -quality 80 "$output_path"
                rm "$temp_output"
            else
                # ImageMagickがない場合はsips（macOS標準）を使用
                if command -v sips >/dev/null 2>&1; then
                    sips -s format jpeg -s formatOptions 80 "$temp_output" --out "$output_path" >/dev/null 2>&1
                    rm "$temp_output"
                else
                    mv "$temp_output" "$output_path"
                fi
            fi
        else
            mv "$temp_output" "$output_path"
        fi
        
        log_success "完了: $filename → $output_filename"
        ((processed_count++))
    else
        log_error "失敗: $filename"
        ((error_count++))
    fi
    
    echo "----------------------------------------"
done

# 処理結果の表示
log_info "処理完了"
log_success "成功: ${processed_count}個"
if [ $error_count -gt 0 ]; then
    log_error "失敗: ${error_count}個"
fi

log_info "出力先: output/ ディレクトリ"
log_info "スクリプト終了"
