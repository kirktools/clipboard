#!/bin/bash
# SwiftUI 宏（如 @State 对应的 libSwiftUIMacros.dylib）仅随完整版 Xcode 提供；
# 若当前环境未配置或指向 CommandLineTools，则优先切回本机完整版 Xcode 工具链与 SDK。

_clipboard_find_xcode_developer_dir() {
  if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    printf '%s\n' '/Applications/Xcode.app/Contents/Developer'
    return 0
  fi
  local candidate
  for candidate in /Applications/Xcode*.app/Contents/Developer; do
    if [[ -d "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

active_developer_dir="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"
if [[ -z "$active_developer_dir" || "$active_developer_dir" == /Library/Developer/CommandLineTools* ]]; then
  if xcode_developer_dir="$(_clipboard_find_xcode_developer_dir)"; then
    export DEVELOPER_DIR="$xcode_developer_dir"
    active_developer_dir="$xcode_developer_dir"
  fi
fi

if [[ -n "$active_developer_dir" && "$active_developer_dir" != /Library/Developer/CommandLineTools* ]]; then
  if [[ "${SDKROOT:-}" == /Library/Developer/CommandLineTools* ]]; then
    unset SDKROOT
  fi
fi
