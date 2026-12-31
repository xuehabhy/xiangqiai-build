#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"$ROOT_DIR/Scripts/build_pikafish_ios.sh"
python3 "$ROOT_DIR/Scripts/generate_xcodeproj.py"
echo "工程文件已生成。现在可以用 Xcode 打开 $ROOT_DIR/XiangqiAI.xcodeproj"
