#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ "$(uname -s)" != Darwin ]]; then
    printf '%s\n' 'Сборка приложения и DMG требует macOS.' >&2
    exit 1
fi

if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --find clang++ >/dev/null 2>&1; then
    printf '%s\n' 'Установите инструменты Apple командой xcode-select --install и повторите сборку.' >&2
    exit 1
fi

if ! command -v brew >/dev/null 2>&1; then
    brew_path="/opt/homebrew/bin/brew"
    [[ -x "$brew_path" ]] || brew_path="/usr/local/bin/brew"
    if [[ ! -x "$brew_path" ]]; then
        printf '%s\n' 'Для сборки установите Homebrew с https://brew.sh/.' >&2
        exit 1
    fi
    eval "$("$brew_path" shellenv)"
fi

if ! brew list --versions qt@5 cmake >/dev/null 2>&1 ||
   [[ ! -x "$(brew --prefix qt@5)/bin/macdeployqt" ]] ||
   ! command -v cmake >/dev/null 2>&1; then
    brew install qt@5 cmake
fi

qt_prefix="$(brew --prefix qt@5)"
deploy_tool="$qt_prefix/bin/macdeployqt"
if [[ ! -x "$deploy_tool" || ! -f "$qt_prefix/lib/cmake/Qt5Script/Qt5ScriptConfig.cmake" ]]; then
    printf '%s\n' 'Проверьте установку qt@5. Для NetEmul нужны macdeployqt и Qt5Script.' >&2
    exit 1
fi

output_dir="${NETEMUL_OUTPUT_DIR:-"$root/dist"}"
mkdir -p "$output_dir"
output_dir="$(cd "$output_dir" && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/netemul-macos.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT

arch="$(uname -m)"
cmake -S "$root" -B "$scratch/build" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES="$arch" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    -DCMAKE_PREFIX_PATH="$qt_prefix"
cmake --build "$scratch/build" --parallel

app="$scratch/build/NetEmul.app"
resources="$app/Contents/Resources"
mkdir -p "$resources"
ditto "$root/doc" "$resources/doc"
ditto "$root/scripts" "$resources/scripts"
ditto "$root/translation" "$resources/translation"
cp "$root/copyright" "$root/GPL-2" "$resources/"

iconset="$scratch/NetEmul.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$root/images/NetEmul.png" \
        --out "$iconset/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$root/images/NetEmul.png" \
        --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$resources/NetEmul.icns"

"$deploy_tool" "$app"
if [[ ! -f "$app/Contents/PlugIns/platforms/libqcocoa.dylib" ]]; then
    printf '%s\n' 'В сборку не попал плагин Qt для macOS.' >&2
    exit 1
fi

# macdeployqt copies Brotli's decoder but can omit the shared codec tables.
frameworks="$app/Contents/Frameworks"
if [[ -f "$frameworks/libbrotlidec.1.dylib" ]]; then
    brotli_prefix="$(brew --prefix brotli)"
    install -m 755 "$brotli_prefix/lib/libbrotlicommon.1.dylib" "$frameworks/libbrotlicommon.1.dylib"
    install -m 755 "$frameworks/libbrotlidec.1.dylib" "$scratch/libbrotlidec.1.dylib"
    install_name_tool -change "@rpath/libbrotlicommon.1.dylib" "@loader_path/libbrotlicommon.1.dylib" \
        "$scratch/libbrotlidec.1.dylib"
    mv -f "$scratch/libbrotlidec.1.dylib" "$frameworks/libbrotlidec.1.dylib"
fi

while IFS= read -r -d '' component; do
    dependencies="$(otool -L "$component")"
    install_id="$(otool -D "$component" | sed -n '2p')"
    if printf '%s\n' "$dependencies" | awk -v id="$install_id" '
        NR == 2 && $1 == id {next}
        NR > 1 && $1 ~ /^\// && $1 !~ /^\/(System\/Library|usr\/lib)\// {print; failed=1}
        END {exit !failed}
    '; then
        printf 'Внешняя библиотека в %s\n' "$component" >&2
        exit 1
    fi
done < <(find "$app/Contents" -type f \
    \( -path '*/MacOS/NetEmul' -o -name '*.dylib' -o -path '*.framework/Versions/*/Qt*' \) -print0)

sign_identity="${NETEMUL_SIGN_IDENTITY:--}"
notary_profile="${NETEMUL_NOTARY_PROFILE:-}"
signing_keychain=()
if [[ -n "${NETEMUL_SIGN_KEYCHAIN:-}" ]]; then
    signing_keychain=(--keychain "$NETEMUL_SIGN_KEYCHAIN")
fi
if [[ "$sign_identity" == - ]]; then
    codesign --force --deep --sign - "$app"
else
    # Sign nested code before the outer bundle so Gatekeeper can verify each component.
    while IFS= read -r -d '' component; do
        codesign --force --timestamp --options runtime ${signing_keychain[@]+"${signing_keychain[@]}"} \
            --sign "$sign_identity" "$component"
    done < <(find "$app/Contents" -depth \( -type f -name '*.dylib' -o -type d -name '*.framework' \) -print0)
    codesign --force --timestamp --options runtime ${signing_keychain[@]+"${signing_keychain[@]}"} \
        --sign "$sign_identity" "$app"
fi
codesign --verify --deep --strict --verbose=2 "$app"

binary="$app/Contents/MacOS/NetEmul"
unset DYLD_LIBRARY_PATH DYLD_FRAMEWORK_PATH QT_PLUGIN_PATH QT_QPA_PLATFORM_PLUGIN_PATH
if ! QT_DEBUG_PLUGINS=1 "$binary" --version; then
    otool -L "$binary" "$app/Contents/PlugIns/platforms/libqcocoa.dylib" >&2
    exit 1
fi
"$binary" --check-startup
for project in "$@"; do
    "$binary" --check-project "$project"
done

if [[ -n "$notary_profile" ]]; then
    ditto -c -k --sequesterRsrc --keepParent "$app" "$scratch/notary-app.zip"
    xcrun notarytool submit "$scratch/notary-app.zip" --wait --keychain-profile "$notary_profile" \
        ${signing_keychain[@]+"${signing_keychain[@]}"}
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
fi

mkdir "$scratch/image"
ditto "$app" "$scratch/image/NetEmul.app"
ln -s /Applications "$scratch/image/Applications"
dmg="NetEmul-macOS-$arch.dmg"
zip="NetEmul-macOS-$arch-app.zip"
hdiutil create -quiet -volname NetEmul -srcfolder "$scratch/image" \
    -format UDZO "$scratch/$dmg"
if [[ -n "$notary_profile" ]]; then
    codesign --force --timestamp ${signing_keychain[@]+"${signing_keychain[@]}"} \
        --sign "$sign_identity" "$scratch/$dmg"
    xcrun notarytool submit "$scratch/$dmg" --wait --keychain-profile "$notary_profile" \
        ${signing_keychain[@]+"${signing_keychain[@]}"}
    xcrun stapler staple "$scratch/$dmg"
    xcrun stapler validate "$scratch/$dmg"
fi
hdiutil verify "$scratch/$dmg"
ditto -c -k --sequesterRsrc --keepParent "$app" "$scratch/$zip"
(cd "$scratch" && shasum -a 256 "$dmg" "$zip" > SHA256SUMS.txt)
mv -f "$scratch/$dmg" "$scratch/$zip" "$scratch/SHA256SUMS.txt" "$output_dir/"
printf '\nОбраз для установки: %s\n' "$output_dir/$dmg"
printf 'Архив с приложением: %s\n' "$output_dir/$zip"
