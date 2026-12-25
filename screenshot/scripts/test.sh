#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

swiftDriver=$(xcrun --find swift)
toolsRoot=${swiftDriver:h:h:h}
libraries="$toolsRoot/Library/Developer"
testOptions=(--disable-xctest --enable-swift-testing)

# Standalone Command Line Tools ship Swift Testing outside SwiftPM's search paths.
if [[ -d "$libraries/Frameworks/Testing.framework" ]]; then
    testOptions+=(
        -Xswiftc "-F$libraries/Frameworks"
        -Xswiftc -plugin-path -Xswiftc "$toolsRoot/usr/lib/swift/host/plugins/testing"
        -Xlinker -rpath -Xlinker "$libraries/Frameworks"
        -Xlinker -rpath -Xlinker "$libraries/usr/lib"
        -Xlinker "-L$libraries/usr/lib"
    )
fi

exec "$swiftDriver" test "${testOptions[@]}" "$@"
