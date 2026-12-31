#!/bin/bash
# background.svg로 DMG 배경 그림을 다시 만든다. dmgbuild가 background@2x.png를 함께 넣는다.
set -euo pipefail
cd "$(dirname "$0")"

chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
profile="$(mktemp -d "${TMPDIR:-/tmp}/agentusage-dmg.XXXXXX")"
trap '/usr/bin/trash "$profile"' EXIT
render() {
  "$chrome" --headless=new --user-data-dir="$profile" --no-first-run --hide-scrollbars --force-device-scale-factor="$1" \
    --window-size=640,400 --screenshot="$PWD/$2" "file://$PWD/background.svg" 2>/dev/null
}
render 1 background.png
render 2 background@2x.png
