#!/usr/bin/env bash
# Renders the app's Buddy (Sources/WatchProtocol/BuddyArt.swift) into the website's sprite sheets:
# website/assets/buddy/<character>-<mood>.webp (lossless), frames.json, and the table in buddy.js.
# Run it again after any change to BuddyArt.swift. Needs Xcode's Swift and cwebp (brew install webp).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="$root/website/assets/buddy"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

command -v cwebp >/dev/null || { echo "cwebp not found: brew install webp" >&2; exit 1; }
swift build -c release --package-path "$here" >/dev/null
"$here/.build/release/render-buddy" sheets "$tmp" 200

mkdir -p "$out"
rm -f "$out"/*.webp
ls "$tmp"/*.png | xargs -P 8 -I{} sh -c 'f="{}"; cwebp -quiet -lossless -z 9 -alpha_filter best "$f" -o "'"$out"'/$(basename "${f%.png}").webp"'
cp "$tmp/frames.json" "$out/frames.json"

# Mirror frames.json into buddy.js (pages open from file:// too, where fetch() can't read it).
python3 - "$out/frames.json" "$root/website/assets/buddy.js" <<'PY'
import json, re, sys
sheets = json.load(open(sys.argv[1]))
rows = {}
for key, s in sheets.items():
    rows.setdefault(key.split("-")[0], []).append('"%s": [%d, %.4f]' % (key, s["frames"], s["seconds"]))
body = "  var SHEETS = {\n" + ",\n".join("    " + ", ".join(r) for r in rows.values()) + "\n  };\n"
js = open(sys.argv[2]).read()
js, n = re.subn(r"(/\* frames:begin \*/\n).*?(  /\* frames:end \*/)", lambda m: m.group(1) + body + m.group(2), js, flags=re.S)
assert n == 1, "frames:begin/end markers not found in buddy.js"
open(sys.argv[2], "w").write(js)
PY
du -ch "$out"/*.webp | tail -1
