#!/bin/bash
# Build and install the native Finder application. All packaging happens at install time.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
if [[ "$(uname -m)" != arm64 ]]; then
    echo "The macOS app requires Apple Silicon." >&2
    exit 1
fi
destination_dir="${1:-/Applications}"
destination="$destination_dir/AI Agent.app"
checkout_id="$(printf '%s' "$root" | shasum -a 256 | cut -d' ' -f1)"
cache="$HOME/Library/Caches/com.aiagent.AIAgentApp/checkouts/$checkout_id"
derived="${AI_AGENT_XCODE_DERIVED_DATA:-$cache/Xcode}"
mkdir -p "$destination_dir"
stage="$(mktemp -d "$destination_dir/.aiagent-install.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/AI Agent.app"

xcodebuild -quiet -project ui/AIAgent.xcodeproj -scheme AIAgentApp -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" ARCHS=arm64 build
product="$derived/Build/Products/Release/AI Agent.app"
codesign --verify --deep --strict "$product"
identity="$(codesign -dv --verbose=4 "$product" 2>&1 | awk '/^Authority=/ && !found {sub(/^Authority=/, ""); print; found=1}')"
if [[ -z "$identity" ]]; then
    echo "Xcode must sign the application with a development or distribution identity." >&2
    exit 1
fi
ditto --noextattr "$product" "$app"
info="$app/Contents/Info.plist"
plutil -replace AIAgentBundledBackend -bool YES "$info"
resources="$app/Contents/Resources"
math="$resources/SwiftMath_SwiftMath.bundle/Contents/Resources"
for asset in "$resources/AppIcon.icns" "$resources/secrets.json" \
        "$math/mathFonts.bundle/latinmodern-math.otf" "$math/SwiftMath-LICENSE.txt"; do
    if [[ ! -s "$asset" ]]; then
        echo "Missing application resource: $asset" >&2
        exit 1
    fi
done

python3.13 scripts/package_macos_backend.py --bundle "$app"
helpers="$cache/native-helpers"
swift build --package-path runtime/AIAgentHelper --scratch-path "$helpers/full-access" \
    -c release --product AIAgentHelper
swift build --package-path runtime/AgentVM --scratch-path "$helpers/guest" \
    -c release --product agentd-mac
mkdir -p "$app/Contents/Helpers" "$app/Contents/Library/LaunchDaemons"
install -m 755 "$helpers/full-access/release/AIAgentHelper" "$app/Contents/MacOS/AIAgentHelper"
install -m 755 "$helpers/guest/release/agentd-mac" "$app/Contents/Helpers/agentd-mac"
install -m 644 ui/AIAgentUI/App/LaunchDaemons/com.aiagent.helper.plist "$app/Contents/Library/LaunchDaemons/"

codesign --force --options runtime --identifier com.aiagent.helper --sign "$identity" "$app/Contents/MacOS/AIAgentHelper"
codesign --force --options runtime --identifier com.aiagent.agentd-mac --sign "$identity" "$app/Contents/Helpers/agentd-mac"
# Match the shipping app's signing contract for microphone and Apple Events access.
codesign --force --entitlements ui/AIAgentUI/App/AIAgentRuntime.entitlements --sign "$identity" "$app"
codesign --verify --deep --strict "$app"

if [[ -L "$destination" ]]; then
    echo "The installation path is a symbolic link: $destination" >&2
    exit 1
fi
mode=create
if [[ -e "$destination" ]]; then
    # Upgrade only an intact copy of this app from the same developer.
    requirement="$(codesign -dr - "$app" 2>&1 | sed -n 's/^designated => //p')"
    [[ -n "$requirement" ]]
    codesign --verify --strict -R="$requirement" "$destination"
    mode=upgrade
fi
# Stage on the same volume. Exclusively create the destination or atomically exchange
# it with the verified prior app. The EXIT trap then removes the superseded bundle.
python3.13 - "$app" "$destination" "$mode" <<'PY'
import ctypes
import os
import sys

source, destination, mode = sys.argv[1:]
libc = ctypes.CDLL(None, use_errno=True)
rename = libc.renamex_np
rename.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint)
flags = 2 if mode == "upgrade" else 4  # Darwin RENAME_SWAP and RENAME_EXCL
if rename(os.fsencode(source), os.fsencode(destination), flags) != 0:
    error = ctypes.get_errno()
    raise OSError(error, os.strerror(error), destination)
PY
if [[ "$destination" == "/Applications/AI Agent.app" ]]; then
    registry=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    # Earlier checkout launchers registered development bundles under the same identifier.
    # Keep their files and point application lookups at the installed copy.
    for cached in "$HOME"/Library/Caches/com.aiagent.AIAgentApp/checkouts/*/AIAgent.app; do
        [[ -f "$cached/Contents/Info.plist" ]] || continue
        identifier="$(plutil -extract CFBundleIdentifier raw -o - "$cached/Contents/Info.plist")"
        if [[ "$identifier" == com.aiagent.AIAgentApp ]]; then
            "$registry" -u "$cached" >/dev/null 2>&1 || true
        fi
    done
    "$registry" -f "$destination"
fi
printf 'Installed %s\n' "$destination"
