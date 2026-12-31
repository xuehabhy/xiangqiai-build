#!/usr/bin/env bash
# Run on a Mac with Xcode 27+: builds the Pikafish engine (device arm64 only) and packs an unsigned IPA
# ready to be signed & installed by Sideloadly / AltStore / SideStore using your own Apple ID.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

BUNDLE_ID="${1:-${BUNDLE_ID:-com.example.XiangqiAI}}"
if [[ "$BUNDLE_ID" == com.example.* ]]; then
  echo "警告：$BUNDLE_ID 属于示例域名，免费 Apple ID 签名可能因重名注册失败。"
  echo "建议传入自定义 Bundle ID，例如：./Scripts/build_unsigned_ipa.sh com.zhangsan.xqai2026"
fi

chmod +x Scripts/*.sh
export SKIP_SIMULATOR=1
export BUNDLE_ID
"$ROOT_DIR/Scripts/setup.sh"

xcodebuild -project XiangqiAI.xcodeproj \
  -scheme XiangqiAI \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

APP_PATH="$ROOT_DIR/build/DerivedData/Build/Products/Release-iphoneos/XiangqiAI.app"
test -d "$APP_PATH"
rm -rf "$ROOT_DIR/build/ipa"
mkdir -p "$ROOT_DIR/build/ipa/Payload"
cp -R "$APP_PATH" "$ROOT_DIR/build/ipa/Payload/"
cd "$ROOT_DIR/build/ipa"
/usr/bin/zip -qry "$ROOT_DIR/XiangqiAI-unsigned.ipa" Payload

echo ""
echo "✅ 未签名 IPA 已生成：$ROOT_DIR/XiangqiAI-unsigned.ipa"
echo "下一步：用 Sideloadly / AltStore 登录你的 Apple ID 对该 IPA 签名安装到 iPhone。"
