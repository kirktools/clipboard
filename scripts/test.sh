#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

source ./scripts/xcode-env.sh
developer_dir="${active_developer_dir:-}"
testing_frameworks="$developer_dir/Library/Developer/Frameworks"
testing_macros="$developer_dir/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"

if [[ -d "$testing_frameworks/Testing.framework" && -f "$testing_macros" ]]; then
  ./scripts/swift.sh test --disable-xctest \
    -Xswiftc -F -Xswiftc "$testing_frameworks" \
    -Xswiftc -load-plugin-library -Xswiftc "$testing_macros" \
    -Xlinker "-F$testing_frameworks" \
    -Xlinker -rpath -Xlinker "$testing_frameworks"
else
  ./scripts/swift.sh test --disable-xctest
fi
