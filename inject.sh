bash
#!/usr/bin/env bash
# usage: ./inject.sh <input.ipa> <SetlogMedia.dylib> [out.ipa]
set -euo pipefail

IPA="${1:?usage: inject.sh <input.ipa> <SetlogMedia.dylib> [out.ipa]}"
DYLIB="${2:?usage: inject.sh <input.ipa> <SetlogMedia.dylib> [out.ipa]}"
OUT="${3:-${IPA%.ipa}-tweaked.ipa}"

[ -f "$IPA" ] || { echo "not found: $IPA"; exit 1; }
[ -f "$DYLIB" ] || { echo "not found: $DYLIB"; exit 1; }

OUT_DIR="$(cd "$(dirname "$OUT")" && pwd)"
OUT="$OUT_DIR/$(basename "$OUT")"

for t in unzip zip otool plutil; do
command -v "$t" >/dev/null || { echo "missing: $t"; exit 1; }
done

if command -v insert_dylib >/dev/null; then
INSERT="insert_dylib"
elif command -v optool >/dev/null; then
INSERT="optool"
else
echo "missing: insert_dylib or optool"; exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

unzip -q "$IPA" -d "$WORK/in"

APP="$(find "$WORK/in/Payload" -maxdepth 1 -name '*.app' -type d | head -n1)"
[ -n "$APP" ] || { echo "Payload/*.app が見つからない"; exit 1; }

EXE_NAME="$(plutil -extract CFBundleExecutable raw -o - "$APP/Info.plist")"
EXE="$APP/$EXE_NAME"
[ -f "$EXE" ] || { echo "executable が見つからない: $EXE"; exit 1; }

DYLIB_NAME="$(basename "$DYLIB")"
cp "$DYLIB" "$APP/$DYLIB_NAME"

LC_PATH="@executable_path/$DYLIB_NAME"
if [ "$INSERT" = "insert_dylib" ]; then
insert_dylib --strip-codesig --inplace "$LC_PATH" "$EXE"
else
optool install -c load -p "$LC_PATH" -t "$EXE"
fi

otool -L "$EXE" | grep -q "$DYLIB_NAME" || { echo "load command が入っていない"; exit 1; }

rm -rf "$APP/_CodeSignature"
find "$APP" -name '*.dylib' -exec codesign --force --sign - {} \; 2>/dev/null || true
codesign --force --sign - "$EXE" 2>/dev/null || true

( cd "$WORK/in" && zip -qry "$OUT" Payload )
echo "done: $OUT"
