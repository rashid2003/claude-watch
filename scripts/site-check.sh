#!/usr/bin/env bash
# Checks website/ and takes screenshots. Usage: scripts/site-check.sh [out_dir]
# Needs Node 22 (unit tests) and Google Chrome (screenshots). Exits non-zero on any FAIL.
set -uo pipefail
cd "$(dirname "$0")/.."
OUT="${1:-${TMPDIR:-/tmp}/site-check}"
mkdir -p "$OUT"
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
fail=0
bad() { echo "FAIL: $*"; fail=1; }
ok() { echo "ok:   $*"; }

# 1. Nothing is loaded from another host (links, og:image and billing's API fetch are fine).
if grep -nE '<(script|img|iframe|source)[^>]+src="https?://|<link[^>]+href="https?://[^"]*"[^>]*rel="(stylesheet|preconnect)"|<link[^>]+rel="(stylesheet|preconnect)"[^>]+href="https?://' website/*.html; then
  bad "external load in html"; else ok "no external loads in html"; fi
if grep -nE '@import|url\(["'"'"']?https?:' website/assets/*.css; then bad "external load in css"; else ok "no external loads in css"; fi

# 2. Future agents only on the landing page, and only next to "coming soon" or "roadmap".
files=$(grep -lE 'Codex|Gemini|Cursor' website/*.html | grep -v '^website/index.html$' || true)
[ -z "$files" ] && ok "future agents only on index" || bad "future agents named in: $files"
if grep -nE 'Codex|Gemini|Cursor' website/index.html | grep -viE 'coming soon|roadmap|affiliated'; then
  bad "future agent named without 'coming soon' or 'roadmap'"; else ok "future agents always marked"; fi

# 3. Only the known addresses appear.
extra=$(grep -ohE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[a-z]{2,}' website/*.html | sort -u | grep -vE '^(hello@lajward\.dev|you@example\.com)$' || true)
[ -z "$extra" ] && ok "only known email addresses" || bad "unexpected addresses: $extra"

# 4. billing.js hooks still exist.
for id in code-apply code-input code-msg email-input; do grep -q "id=\"$id\"" website/pricing.html || bad "pricing.html lost #$id"; done
for p in pro_monthly pro_yearly lifetime; do
  grep -q "data-price=\"$p\"" website/index.html || bad "index.html lost data-price=$p"
  grep -q "data-price=\"$p\"" website/pricing.html || bad "pricing.html lost data-price=$p"
  grep -q "data-checkout=\"$p\"" website/pricing.html || bad "pricing.html lost data-checkout=$p"
done
ok "billing hooks checked"

# 4b. The landing's Buddy and notification hooks (companion.js, companion-core.js) still exist.
for t in $(grep -oE 'target: "#[a-z-]+"' website/assets/companion-core.js | sed 's/.*#//; s/"//' | sort -u); do
  grep -q "id=\"$t\"" website/index.html || bad "index.html lost #$t (a companion note scrolls to it)"
done
grep -q 'id="stage"' website/index.html || bad "index.html lost #stage (the companion's seat)"
for c in stage-spot stage-host stage-ghost stage-name stage-desc stage-away; do
  grep -q "class=\"$c\"" website/index.html || bad "index.html lost .$c"
done
for ch in blobby pixel bolt; do grep -q "class=\"pick-c\" data-char=\"$ch\"" website/index.html || bad "index.html lost the $ch picker card"; done
for p in pet walks bubble; do grep -q "data-pref=\"$p\"" website/index.html || bad "index.html lost the $p switch"; done
ok "buddy hooks checked"

# 4d. The hero is the real window plus the reset card for its limited account; no avatar arc.
grep -qE 'class="(crew|crew-i)[ "]' website/index.html && bad "index.html still has the hero's avatar arc (.crew)"
grep -q 'id="reset-card"' website/index.html || bad "index.html lost the hero's reset card (#reset-card)"
for n in "Refactor the billing worker" "Migrate the D1 schema" "Fix flaky invoice tests"; do
  grep -q "<b>$n</b>" website/index.html || bad "reset card lost the chat '$n' (it must match mac-overview-dark)"
done
grep -q 'assets/shots/mac-overview-dark.png' website/index.html || bad "hero lost the mac-overview-dark screenshot"
ok "hero checked"

# 4c. App visuals are the real screenshots: every one used exists as PNG + WebP, sits in a <picture>
#     with a WebP source, and has width, height and alt text.
for n in $(grep -ohE 'assets/shots/[a-z0-9-]+\.(png|webp)' website/*.html | sed 's/.*\///; s/\.[a-z]*$//' | sort -u); do
  [ -f "website/assets/shots/$n.png" ] && [ -f "website/assets/shots/$n.webp" ] || bad "shot $n is missing its PNG or WebP"
done
imgs=$(grep -ohE '<img [^>]*assets/shots/[^>]*>' website/*.html)
[ -n "$imgs" ] || bad "no screenshots on the site"
while IFS= read -r t; do
  [ -z "$t" ] && continue
  echo "$t" | grep -qE ' width="[0-9]+"' && echo "$t" | grep -qE ' height="[0-9]+"' && echo "$t" | grep -qE ' alt="[^"]{12,}"' \
    || bad "screenshot without width/height/alt: ${t:0:90}"
done <<<"$imgs"
pics=$(grep -oE '<picture[^>]*><source type="image/webp" srcset="assets/shots/[a-z0-9-]+\.webp"><img src="assets/shots/[a-z0-9-]+\.png"' website/*.html | wc -l | tr -d ' ')
[ "$pics" -eq "$(echo "$imgs" | wc -l | tr -d ' ')" ] || bad "a screenshot is not in a <picture> with a WebP source ($pics of $(echo "$imgs" | wc -l | tr -d ' '))"
ok "screenshots checked"

# 5. Every local link resolves (file, and #anchor where given).
for f in website/*.html; do
  for href in $(grep -oE 'href="[^"#:]*\.html(#[a-z0-9-]+)?"|href="#[a-z0-9-]+"' "$f" | sed 's/href="//;s/"$//'); do
    file="${href%%#*}"; anchor=""; [[ "$href" == *"#"* ]] && anchor="${href#*#}"
    target="$f"; [ -n "$file" ] && target="website/$file"
    [ -f "$target" ] || { bad "$f → $href (no file)"; continue; }
    [ -z "$anchor" ] || grep -q "id=\"$anchor\"" "$target" || bad "$f → $href (no #$anchor)"
  done
done
ok "links checked"

# 6. Unit tests.
node --test Tests/website/*.test.js >"$OUT/unit.txt" 2>&1 && ok "unit tests" || bad "unit tests (see $OUT/unit.txt)"

# 7. Layout and screenshots: every page at 1440 and 375, reduced motion (shows final states).
# Headless Chrome will not open a window narrower than 500px, so each page is first loaded into
# iframes of the exact widths from a generated harness: that pass measures the page height and any
# horizontal overflow. The 375 screenshot is then taken of a 375px iframe centred in a 501px window
# and cropped back to 375 (sips crops around the centre; its --cropOffset ignores an offset of 0).
if [ ! -x "$CHROME" ]; then
  bad "Google Chrome not found at $CHROME (set CHROME=...)"
  exit 1
fi
flags=(--headless=new --disable-gpu --hide-scrollbars --force-prefers-reduced-motion
       --allow-file-access-from-files --user-data-dir="$OUT/chrome")
pages=()
for f in website/*.html; do pages+=("$(basename "$f" .html)"); done

{
  echo '<!doctype html><html><body style="margin:0"><pre id="r">pending</pre>'
  for n in "${pages[@]}"; do
    for w in 1440 375; do
      echo "<iframe data-n=\"$n\" src=\"file://$PWD/website/$n.html\" style=\"width:${w}px;height:900px;border:0;display:block\"></iframe>"
    done
  done
  cat <<'JS'
<script>
window.addEventListener("load", function () { setTimeout(function () {
  var out = [];
  document.querySelectorAll("iframe").forEach(function (f) {
    var d = f.contentDocument, w = f.offsetWidth;
    var sw = Math.max(d.documentElement.scrollWidth, d.body.scrollWidth);
    var sh = Math.max(d.documentElement.scrollHeight, d.body.scrollHeight);
    out.push(["M", f.getAttribute("data-n"), w, sw, sh].join(" "));
  });
  document.getElementById("r").textContent = out.join("\n");
}, 800); });
</script></body></html>
JS
} >"$OUT/measure.html"
"$CHROME" "${flags[@]}" --window-size=1600,900 --virtual-time-budget=6000 --dump-dom \
  "file://$OUT/measure.html" </dev/null 2>/dev/null | grep -E '^M |^<html.*<pre id="r">M ' | sed 's/.*<pre id="r">//; s/<\/pre>.*//' >"$OUT/measure.txt"
[ "$(wc -l <"$OUT/measure.txt")" -eq $(( ${#pages[@]} * 2 )) ] || bad "layout pass measured $(wc -l <"$OUT/measure.txt" | tr -d ' ') of $(( ${#pages[@]} * 2 )) page widths (see $OUT/measure.txt)"

# One screenshot, tried up to 3 times: Chrome now and then fails on a profile that the previous
# run is still letting go of. stdin is closed so Chrome cannot eat the loop's input.
shot() { # shot <out.png> <width> <height> <url>
  local i
  for i in 1 2 3; do
    rm -f "$1"
    "$CHROME" "${flags[@]}" --window-size="$2,$3" --virtual-time-budget=4000 \
      --screenshot="$1" "$4" </dev/null >/dev/null 2>&1 && [ -s "$1" ] && return 0
    sleep 1
  done
  return 1
}

while read -r _ n w sw sh; do
  [ "$sw" -le "$w" ] && ok "$n at $w: no horizontal overflow" || bad "$n at $w: content is ${sw}px wide"
  h=$(( sh > 16000 ? 16000 : sh ))
  [ "$sh" -le 16000 ] || echo "note: $n at $w is ${sh}px tall; the screenshot stops at 16000px"
  if [ "$w" = 1440 ]; then
    shot "$OUT/$n-1440.png" 1440 "$h" "file://$PWD/website/$n.html" || bad "screenshot $n-1440"
  else
    printf '<!doctype html><html><body style="margin:0;background:#000"><iframe src="file://%s" style="width:375px;height:%spx;border:0;display:block;margin-left:63px"></iframe></body></html>\n' \
      "$PWD/website/$n.html" "$h" >"$OUT/frame-$n.html"
    shot "$OUT/$n-375.png" 501 "$h" "file://$OUT/frame-$n.html" || bad "screenshot $n-375"
    sips -c "$h" 375 "$OUT/$n-375.png" >/dev/null 2>&1 || bad "crop $n-375"
  fi
done <"$OUT/measure.txt"
ok "screenshots in $OUT"

exit $fail
