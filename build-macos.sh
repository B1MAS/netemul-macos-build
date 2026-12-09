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

# Qt 5's deployment tool can miss transitive Homebrew dylibs named via @rpath.
frameworks="$app/Contents/Frameworks"
brew_prefix="$(brew --prefix)"
while :; do
    copied=0
    while IFS= read -r -d '' component; do
        while IFS= read -r dependency; do
            name="${dependency##*/}"
            [[ "$dependency" == "@rpath/$name" && ! -e "$frameworks/$name" ]] || continue
            for candidate in "$brew_prefix"/opt/*/lib/"$name"; do
                [[ -f "$candidate" ]] || continue
                cp -L "$candidate" "$frameworks/$name"
                chmod u+w "$frameworks/$name"
                install_name_tool -id "@rpath/$name" "$frameworks/$name"
                copied=$((copied + 1))
                break
            done
            if [[ ! -f "$frameworks/$name" ]]; then
                printf 'Не найдена библиотека %s для %s\n' "$name" "$component" >&2
                exit 1
            fi
        done < <(otool -L "$component" | awk 'NR > 1 && $1 ~ /^@rpath\/[^/]+\.dylib$/ {print $1}')
    done < <(find "$app/Contents" -type f \
        \( -path '*/MacOS/NetEmul' -o -name '*.dylib' -o -path '*.framework/Versions/*/Qt*' \) -print0)
    if [[ "$copied" == 0 ]]; then
        break
    fi
done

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

codesign --force --deep --sign "${NETEMUL_SIGN_IDENTITY:--}" "$app"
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

mkdir "$scratch/image"
ditto "$app" "$scratch/image/NetEmul.app"
ln -s /Applications "$scratch/image/Applications"
dmg="NetEmul-macOS-$arch.dmg"
hdiutil create -quiet -volname NetEmul -srcfolder "$scratch/image" \
    -format UDZO "$scratch/$dmg"
hdiutil verify "$scratch/$dmg"
mv -f "$scratch/$dmg" "$output_dir/$dmg"
printf '\nОбраз для установки: %s\n' "$output_dir/$dmg"
