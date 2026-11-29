#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

config="${1:-release}"
case "$config" in debug|release) ;; *) echo "Use debug or release." >&2; exit 2 ;; esac
checkout_id="$(pwd -P | cksum | cut -d' ' -f1)"
scratch="${KEYHARBOR_BUILD_DIR:-$(getconf DARWIN_USER_TEMP_DIR)keyharbor-$checkout_id}"
swift build --scratch-path "$scratch" -j 8 -c "$config" --product KeyHarbor --force-resolved-versions
bin_dir="$(swift build --scratch-path "$scratch" -c "$config" --show-bin-path)"
distribution="${KEYHARBOR_DIST_DIR:-$PWD/dist}"
mkdir -p "$distribution"
stage="$(mktemp -d "$distribution/.package-XXXXXX")"
trap 'rm -rf "$stage"' EXIT
bundle="$stage/KeyHarbor.app"
resources="$bundle/Contents/Resources"
mkdir -p "$bundle/Contents/MacOS" "$resources"
install -m 755 "$bin_dir/KeyHarbor" "$bundle/Contents/MacOS/KeyHarbor"
install -m 644 Resources/Info.plist "$bundle/Contents/Info.plist"

iconset="$scratch/KeyHarbor.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    sips -s format png -z "$size" "$size" Resources/KeyHarbor.svg --out "$iconset/icon_${size}x${size}.png" >/dev/null
    pixels=$((size * 2))
    sips -s format png -z "$pixels" "$pixels" Resources/KeyHarbor.svg --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$resources/KeyHarbor.icns"
for resource in "$bin_dir"/*.bundle; do
    [[ ! -d "$resource" ]] || ditto "$resource" "$resources/$(basename "$resource")"
done

notices="$resources/ThirdParty"
mkdir -p "$notices"
kdbxkit_dir="$scratch/checkouts/KDBXKit"
[[ -d "$kdbxkit_dir" ]] || kdbxkit_dir="../KDBXKit"
install -m 644 "$kdbxkit_dir/LICENSE" "$notices/KDBXKit.txt"
for package in swift-crypto swift-log swift-asn1; do
    install -m 644 "$scratch/checkouts/$package/LICENSE.txt" "$notices/$package.txt"
done
install -m 644 "$kdbxkit_dir/Sources/CArgon2/LICENSE" "$notices/Argon2.txt"
install -m 644 "$scratch/checkouts/swift-crypto/NOTICE.txt" "$notices/BoringSSL.txt"
install -m 644 Resources/zxcvbn-NOTICE.txt "$notices/zxcvbn.txt"
install -m 644 Resources/eff-NOTICE.txt "$notices/eff-wordlist.txt"
codesign --force --sign - --options runtime "$bundle"
codesign --verify --strict "$bundle"
product="$distribution/KeyHarbor.app"
swift -e '
import Foundation
let source = URL(fileURLWithPath: CommandLine.arguments[1])
let product = URL(fileURLWithPath: CommandLine.arguments[2])
let fs = FileManager.default
if fs.fileExists(atPath: product.path) {
    _ = try fs.replaceItemAt(product, withItemAt: source, options: .usingNewMetadataOnly)
} else {
    try fs.moveItem(at: source, to: product)
}
' "$bundle" "$product"
echo "$product"
