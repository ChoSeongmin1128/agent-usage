#!/bin/bash
# Xcode가 앱을 빌드하기 전에 Rust 조회 코드를 정적 라이브러리로 만든다. 바뀐 것이 없으면 바로 끝난다.
set -euo pipefail

# Xcode는 로그인 셸의 PATH를 물려받지 않는다.
export PATH="${CARGO_HOME:-$HOME/.cargo}/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
if ! command -v cargo >/dev/null; then
    echo "error: Rust가 없습니다. https://rustup.rs 에서 설치하세요." >&2
    exit 1
fi

cargo build --release --locked --lib \
    --manifest-path "$SRCROOT/core/Cargo.toml" \
    --target aarch64-apple-darwin \
    --target-dir "$OBJROOT/agentusage-core"
