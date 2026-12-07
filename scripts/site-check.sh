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
HTML=(website/*.html website/articles/*.html)

# 1. Nothing is loaded from another host (links and og:image are fine).
if grep -nE '<(script|img|iframe|source)[^>]+src="https?://|<link[^>]+href="https?://[^"]*"[^>]*rel="(stylesheet|preconnect)"|<link[^>]+rel="(stylesheet|preconnect)"[^>]+href="https?://' "${HTML[@]}"; then
  bad "external load in html"; else ok "no external loads in html"; fi
if grep -nE '@import|url\(["'"'"']?https?:' website/assets/*.css; then bad "external load in css"; else ok "no external loads in css"; fi

# 2. Future agents are only ever named as planned, or in the trademark notice. Cursor is gone.
if grep -nE 'Codex|Gemini' "${HTML[@]}" | grep -viE 'planned|trademark'; then
  bad "Codex or Gemini named without 'planned' (or outside the trademark notice)"; else ok "future agents always marked planned"; fi
if grep -n 'Cursor' "${HTML[@]}"; then bad "Cursor is named"; else ok "no Cursor"; fi

# 3. Only the known addresses appear.
extra=$(grep -ohE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[a-z]{2,}' "${HTML[@]}" | sort -u | grep -vE '^(hello@lajward\.dev|you@example\.com)$' || true)
[ -z "$extra" ] && ok "only known email addresses" || bad "unexpected addresses: $extra"

# 4. No pricing page, checkout or prices: Pro is an App Store subscription and the site shows no price.
for f in pricing.html thanks.html assets/billing.js assets/terminal.js; do [ -e "website/$f" ] && bad "website/$f should be gone"; done
if grep -nE 'pricing\.html|thanks\.html|billing\.js|terminal\.js|data-price=|data-checkout=|[Ss]tripe|billing\.sessionwatch|\$[0-9]' "${HTML[@]}" website/assets/*.js; then
  bad "pricing, billing or a price is still referenced"; else ok "no pricing, billing or prices"; fi

# 4e. Compliance (docs/superpowers/specs/2026-12-07-launch-site.md): phrases the site must never use, in
#     the text of any page, and the independence/trademark notice in every footer.
for f in "${HTML[@]}"; do
  txt=$(sed -e 's/<[^>]*>/ /g' "$f")
  hits=$(echo "$txt" | grep -noiE 'every account|cap resets?|back the moment|unlimited|remote desktop|rotate accounts|official|partner|beat (the |your )?limits?|avoid (the |your )?limits?|24/7|while you sleep|unattended|share with your team|sign in with (Claude|ChatGPT|Google)|supercharge|seamless|revolutionary|magic' || true)
  [ -z "$hits" ] || bad "$f uses a banned phrase: $(echo $hits | head -c 200)"
  grep -q 'not affiliated with, endorsed by or sponsored by Anthropic, OpenAI or Google' "$f" || bad "$f lacks the independence notice"
  grep -q 'does not raise or bypass any limit' "$f" || bad "$f lacks the 'does not raise or bypass any limit' line"
  grep -q 'trademarks of Apple Inc' "$f" || bad "$f lacks the Apple credit line"
  grep -q 'trademarks of Anthropic, PBC' "$f" || bad "$f lacks the Anthropic trademark line"
  [ "$(grep -c '<h1' "$f")" -eq 1 ] || bad "$f does not have exactly one h1"
  if [ "$(basename "$f")" != 404.html ]; then
    grep -qE '<link rel="canonical" href="https://swatch\.lajward\.dev/[a-z0-9/-]*">' "$f" || bad "$f lacks a canonical link"
  fi
  grep -q 'sessionwatch\.lajward\.co' "$f" && bad "$f still uses the old domain"
done
ok "compliance phrases, notices, h1 and canonical checked"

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

# 4d. The hero is the real Chats window plus the prompt its needs-you chat is waiting on; no avatar arc.
grep -qE 'class="(crew|crew-i)[ "]' website/index.html && bad "index.html still has the hero's avatar arc (.crew)"
grep -q 'id="prompt-card"' website/index.html || bad "index.html lost the hero's prompt card (#prompt-card)"
grep -q '<b>Tune the relay timeouts</b>' website/index.html || bad "prompt card lost its chat (it must match mac-chats and ios-prompt)"
grep -q '<code class="pc-cmd">npx wrangler deploy --env staging</code>' website/index.html || bad "prompt card lost its command"
grep -q 'assets/shots/mac-chats.png' website/index.html || bad "hero lost the mac-chats screenshot"
ok "hero checked"

# 4c. App visuals are the real screenshots: every one used exists as PNG + WebP, sits in a <picture>
#     with a WebP source, and has width, height and alt text.
for n in $(grep -ohE 'assets/shots/[a-z0-9-]+\.(png|webp)' "${HTML[@]}" | sed 's/.*\///; s/\.[a-z]*$//' | sort -u); do
  [ -f "website/assets/shots/$n.png" ] && [ -f "website/assets/shots/$n.webp" ] || bad "shot $n is missing its PNG or WebP"
done
imgs=$(grep -ohE '<img [^>]*assets/shots/[^>]*>' "${HTML[@]}")
[ -n "$imgs" ] || bad "no screenshots on the site"
while IFS= read -r t; do
  [ -z "$t" ] && continue
  echo "$t" | grep -qE ' width="[0-9]+"' && echo "$t" | grep -qE ' height="[0-9]+"' && echo "$t" | grep -qE ' alt="[^"]{12,}"' \
    || bad "screenshot without width/height/alt: ${t:0:90}"
done <<<"$imgs"
pics=$(grep -ohE '<picture[^>]*><source type="image/webp" srcset="(\.\./)?assets/shots/[a-z0-9-]+\.webp"><img src="(\.\./)?assets/shots/[a-z0-9-]+\.png"' "${HTML[@]}" | wc -l | tr -d ' ')
[ "$pics" -eq "$(echo "$imgs" | wc -l | tr -d ' ')" ] || bad "a screenshot is not in a <picture> with a WebP source ($pics of $(echo "$imgs" | wc -l | tr -d ' '))"
ok "screenshots checked"

# 5. Every local link resolves (file, and #anchor where given), relative to the page's folder.
for f in "${HTML[@]}"; do
  for href in $(grep -oE 'href="[^"#:]*\.html(#[a-z0-9-]+)?"|href="#[a-z0-9-]+"' "$f" | sed 's/href="//;s/"$//'); do
    file="${href%%#*}"; anchor=""; [[ "$href" == *"#"* ]] && anchor="${href#*#}"
    target="$f"; [ -n "$file" ] && target="$(dirname "$f")/$file"
    [ -f "$target" ] || { bad "$f → $href (no file)"; continue; }
    [ -z "$anchor" ] || grep -q "id=\"$anchor\"" "$target" || bad "$f → $href (no #$anchor)"
  done
done
ok "links checked"

# 5b. SEO: titles, descriptions, canonical and og tags, JSON-LD (parses; FAQPage matches the visible FAQ),
#     sitemap.xml, robots.txt, llms.txt, and every local link in the guides.
node scripts/site-seo.mjs >"$OUT/seo.txt" 2>&1 && ok "seo (see $OUT/seo.txt)" || { grep FAIL "$OUT/seo.txt"; bad "seo checks (see $OUT/seo.txt)"; }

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
pages=()   # paths under website/ without .html, e.g. index, articles/index
for f in "${HTML[@]}"; do r="${f#website/}"; pages+=("${r%.html}"); done
# Where each page is loaded from. 404.html uses root paths (/assets/...) because the host serves it at
# any URL; a copy with those pointed at website/ stands in for it here.
sed -E "s#(href|src)=\"/#\\1=\"file://$PWD/website/#g" website/404.html >"$OUT/404.html"
page_path() { [ "$1" = 404 ] && echo "$OUT/404.html" || echo "$PWD/website/$1.html"; }

{
  echo '<!doctype html><html><body style="margin:0"><pre id="r">pending</pre>'
  for n in "${pages[@]}"; do
    for w in 1440 375; do
      echo "<iframe data-n=\"$n\" src=\"file://$(page_path "$n")\" style=\"width:${w}px;height:900px;border:0;display:block\"></iframe>"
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
  p="$n"; n="${n//\//-}"   # the screenshot's name: articles/index -> articles-index
  h=$(( sh > 16000 ? 16000 : sh ))
  [ "$sh" -le 16000 ] || echo "note: $n at $w is ${sh}px tall; the screenshot stops at 16000px"
  if [ "$w" = 1440 ]; then
    shot "$OUT/$n-1440.png" 1440 "$h" "file://$(page_path "$p")" || bad "screenshot $n-1440"
  else
    printf '<!doctype html><html><body style="margin:0;background:#000"><iframe src="file://%s" style="width:375px;height:%spx;border:0;display:block;margin-left:63px"></iframe></body></html>\n' \
      "$(page_path "$p")" "$h" >"$OUT/frame-$n.html"
    shot "$OUT/$n-375.png" 501 "$h" "file://$OUT/frame-$n.html" || bad "screenshot $n-375"
    sips -c "$h" 375 "$OUT/$n-375.png" >/dev/null 2>&1 || bad "crop $n-375"
  fi
done <"$OUT/measure.txt"
ok "screenshots in $OUT"

exit $fail
