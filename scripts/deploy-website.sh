#!/usr/bin/env bash
# Deploy the website to https://swatch.lajward.dev/ (Cloudflare Worker "sessionwatch", static assets).
# Usage: CLOUDFLARE_API_TOKEN=… CLOUDFLARE_ACCOUNT_ID=… scripts/deploy-website.sh path/to/SessionWatch-X.Y.Z.dmg
# The DMG is not kept in git; it is served at /downloads/SessionWatch.dmg. Its SHA-256 must match download.html.
set -euo pipefail
cd "$(dirname "$0")/.."
dmg="${1:?usage: $0 path/to/SessionWatch.dmg}"
sum=$(shasum -a 256 "$dmg" | cut -d' ' -f1)
grep -q "$sum" website/download.html || { echo "download.html does not list SHA-256 $sum" >&2; exit 1; }
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
rsync -a --exclude README.md --exclude wrangler.jsonc website/ "$stage/"
mkdir -p "$stage/downloads"
cp "$dmg" "$stage/downloads/SessionWatch.dmg"
npx -y wrangler@4 deploy --config website/wrangler.jsonc --assets "$stage"
