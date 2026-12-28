#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p .build/cache
export CLANG_MODULE_CACHE_PATH="$PWD/.build/cache"
export MACOSX_DEPLOYMENT_TARGET=13.0
# Some mixed Command Line Tools installations declare SwiftBridging twice.
# Hide just the duplicate for this build, without changing the toolchain.
overlay=(-swift-version 5)
headers="$(xcode-select -p)/usr/include/swift"
if grep -qs 'module SwiftBridging' "$headers/module.modulemap" && grep -qs 'module SwiftBridging' "$headers/bridging.modulemap"; then
    touch .build/empty
    echo "{ 'version':0, 'roots':[{'type':'file','name':'$headers/bridging.modulemap','external-contents':'$PWD/.build/empty'}]}" > .build/overlay.yaml
    overlay+=(-vfsoverlay .build/overlay.yaml)
fi
inc=Sources/Metrics/include
clang -O2 -Wall -I"$inc" -c Sources/Metrics/Metrics.c -o .build/Metrics.o
swiftc "${overlay[@]}" -O -I "$inc" -enable-testing -emit-module -emit-library -static -module-name WidgetCore Sources/WidgetCore/*.swift -o .build/libWidgetCore.a
flags=(-I "$inc" -I .build -L .build -lWidgetCore .build/Metrics.o -framework IOKit)
if [[ ${1:-} == test ]]; then
    swiftc "${overlay[@]}" "${flags[@]}" Tests/WidgetCoreTests/main.swift -o .build/tests
    .build/tests
    swiftc "${overlay[@]}" "${flags[@]}" Sources/Monitor/ComparisonTools.swift Tests/ComparisonTests/main.swift -o .build/comparison-tests
    .build/comparison-tests
    swiftc "${overlay[@]}" "${flags[@]}" Sources/Monitor/{Bandwidth,Downloads,TransferProgress,TransferJournal,Events,LibraryView,Relocate,Style}.swift Tests/QueueTests/main.swift -o .build/queue-tests
    .build/queue-tests
    /usr/bin/python3 -B Tests/test_limits.py
    /usr/bin/python3 -B Tests/test_live_bandwidth.py
    /usr/bin/python3 -B Tests/test_provider_progress.py
    /usr/bin/python3 -B Tests/test_remote_library.py
    /usr/bin/python3 -B Tests/test_training_log.py
    /usr/bin/python3 -B Tests/test_wandb_cloud.py
    /usr/bin/python3 -B Tests/test_wandb_local.py
    /usr/bin/python3 -B Tests/test_wandb_remote.py
    /usr/bin/python3 -B Tests/test_transfer.py
    exit
fi
if [[ ${1:-} == widget-preview ]]; then
    # The desktop widget cannot be captured on the desktop, so its views are drawn to .build instead.
    swiftc "${overlay[@]}" -target "$(uname -m)-apple-macos14.0" -parse-as-library -D BENCH_WIDGET_PREVIEW \
        Sources/WidgetCore/WidgetStatus.swift Sources/Widget/*.swift Tools/WidgetPreview.swift -o .build/widget-preview
    .build/widget-preview .build
    exit
fi
if [[ ${1:-} == icon ]]; then
    # The site carries two copies of the icon. This redraws them from the same code as the app's.
    swiftc "${overlay[@]}" -parse-as-library Tools/Icon.swift Sources/Monitor/Mark.swift Sources/Monitor/PetArt.swift -o .build/icon
    .build/icon docs/assets
    exit
fi
app="Bench.app"
mkdir -p "$app/Contents/MacOS"
mkdir -p .build/Bench.iconset "$app/Contents/Resources"
# The icon is the pet at home, so it is drawn by the pet's own code.
swiftc "${overlay[@]}" -parse-as-library Tools/Icon.swift Sources/Monitor/Mark.swift Sources/Monitor/PetArt.swift -o .build/icon
.build/icon
swiftc "${overlay[@]}" -O "${flags[@]}" Sources/Monitor/*.swift -o "$app/Contents/MacOS/Monitor"
swiftc "${overlay[@]}" -O "${flags[@]}" Sources/Agent/main.swift -o "$app/Contents/MacOS/monitorctl"
cp Resources/provider_progress.py Resources/transfer.py Resources/remote_library.py Resources/training_log.py Resources/wandb_cloud.py Resources/wandb_local.py Resources/wandb_remote.py "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
# The desktop widget is a sandboxed extension for macOS 14 and later. It is signed first, with its
# own entitlements, so the app's signature seals it as it is.
widget="$app/Contents/PlugIns/BenchWidget.appex"
mkdir -p "$widget/Contents/MacOS"
swiftc "${overlay[@]}" -O -target "$(uname -m)-apple-macos14.0" -parse-as-library -application-extension \
    Sources/WidgetCore/WidgetStatus.swift Sources/Widget/*.swift \
    -Xlinker -e -Xlinker _NSExtensionMain -o "$widget/Contents/MacOS/BenchWidget"
cp Sources/Widget/Info.plist "$widget/Contents/"
codesign --force --sign - --entitlements Sources/Widget/BenchWidget.entitlements "$widget"
codesign --force --sign - "$app"
echo "$PWD/$app"
