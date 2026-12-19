#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

source ./scripts/xcode-env.sh

# 将构建缓存留在项目内，适用于受限环境，也便于清理。
mkdir -p .build/module-cache .build/cache .build/config .build/security
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache"
exec /usr/bin/xcrun swift "$@" --build-system native --disable-sandbox --cache-path "$PWD/.build/cache" --config-path "$PWD/.build/config" --security-path "$PWD/.build/security"
