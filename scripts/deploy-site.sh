#!/usr/bin/env bash
# Deploys The Inkfall Vault walkthrough (site/ plus the three app screenshots in docs/media and two unedited eval
# reports) as a static-assets-only Cloudflare Worker served at https://inkfall.alextrosen.dev (a Worker custom domain
# attached once; workers.dev is off). No code runs per request and the page has no JavaScript. The app itself is not
# deployed: it needs its Python server.
#
#   scripts/deploy-site.sh --dry-run [--allow-dirty]   assemble, audit, `cf deploy --dry-run` (uploads nothing)
#   scripts/deploy-site.sh                             assemble, audit and deploy (needs a clean tree)
#   scripts/deploy-site.sh --self-test                 check that the audit refuses what it should
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/.cloudflare/output/v0"
ASSETS="$OUT/workers/default/assets"
SITE_URL="https://inkfall.alextrosen.dev"
# The files the page quotes and links, copied unedited: "source in the repo:served name under evidence/".
EVIDENCE=(
  "eval/reports/adversarial.json:adversarial.json"
  "eval/reports/latest.json:retrieval-eval.json"
)
# The screenshots the page shows (1280x760 each), served under shots/.
SHOTS=(generated-answer citation-verified faithfulness-console)
# The share-card image.
SHARE_IMAGE="docs/media/generated-answer.png"
# The only script allowed: the page's JSON-LD data block, on its own line, matched by the SHA-256 of that line.
# Change the JSON-LD and the hash must change with it.
LD_JSON_SHA256="b726f3d194e8feb96770dc26dcb59c19336eb190251d2c1724aacfd7378fb16d"

HEADERS="/*
  Content-Security-Policy: default-src 'none'; style-src 'self'; img-src 'self'; font-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; upgrade-insecure-requests
  Strict-Transport-Security: max-age=31536000
  X-Content-Type-Options: nosniff
  X-Frame-Options: DENY
  Referrer-Policy: no-referrer
  Cross-Origin-Opener-Policy: same-origin
  Permissions-Policy: camera=(), microphone=(), geolocation=(), payment=(), usb=(), interest-cohort=()

/evidence/*.txt
  Content-Type: text/plain; charset=utf-8

/evidence/*.json
  Content-Type: application/json; charset=utf-8
"

# audit DIR: prints one line per problem; exit 1 if any.
audit() {
  local dir="$1" bad=0 f rel
  [[ -f "$dir/index.html" ]] || { echo "index.html is missing"; bad=1; }
  while IFS= read -r -d '' f; do
    rel="${f#"$dir"/}"
    case "$rel" in .* | */.*) echo "dotfile: $rel"; bad=1 ;; esac
    case "$rel" in *.html | *.css | favicon.svg | fonts/*.woff2 | fonts/*.txt | og.png | shots/*.png | evidence/*.txt | evidence/*.json | robots.txt | sitemap.xml | _headers) ;; *) echo "not allowed in the site: $rel"; bad=1 ;; esac
    if [[ "$rel" != *.png && "$rel" != *.woff2 ]] && grep -q -i -E '/Users/|alexrosen|atrosen1|@gmail\.com' "$f"; then echo "personal path or address in $rel"; bad=1; fi
    if [[ "$rel" == *.html ]]; then
      local line
      while IFS= read -r line; do
        [[ "$(printf '%s\n' "$line" | shasum -a 256 | cut -d' ' -f1)" == "$LD_JSON_SHA256" ]] || { echo "script in $rel"; bad=1; }
      done < <(grep -i '<script' "$f")
      # Nothing may be loaded from another origin; plain <a> links out are fine.
      # The page's own canonical link names this site and loads nothing.
      if sed "s#<link rel=\"canonical\" href=\"$SITE_URL/\">##g" "$f" |
        grep -o -i -E '<(img|link|iframe|source|video|audio|embed|object)[^>]*(src|href)="(https?:)?//' | grep -q .; then
        echo "loads from another origin: $rel"; bad=1
      fi
      local ref
      while IFS= read -r ref; do
        [[ -f "$dir/$ref" ]] || { echo "$rel points to a missing file: /$ref"; bad=1; }
      done < <(grep -o -E '(src|href)="/[^"]+"' "$f" | sed -E 's/^(src|href)="\///; s/"$//')
    fi
  done < <(find "$dir" -type f -print0)
  return "$bad"
}

self_test() {
  local t; t="$(mktemp -d)"; trap 'rm -rf "$t"' RETURN
  mkdir -p "$t/good/evidence" "$t/bad"
  printf '<link rel="canonical" href="%s/"><link rel="icon" href="/favicon.svg">' "$SITE_URL" > "$t/good/index.html"
  printf '<link rel="stylesheet" href="/site.css"><a href="/evidence/r.txt">r</a><a href="https://example.org/">x</a>' >> "$t/good/index.html"
  : > "$t/good/site.css"; : > "$t/good/favicon.svg"; : > "$t/good/evidence/r.txt"
  audit "$t/good" > "$t/good.out" || { echo "FAIL: clean site refused:"; cat "$t/good.out"; return 1; }
  printf '<script src="/x.js"></script><img src="https://cdn.example/a.png"><a href="/evidence/missing.txt">m</a>' > "$t/bad/index.html"
  printf 'p { background: url("/%s") }' "Users/someone/x.png" > "$t/bad/site.css"
  : > "$t/bad/notes.json"; : > "$t/bad/.env"
  printf '<link rel="canonical" href="https://other.example/">' > "$t/bad/other.html"
  if audit "$t/bad" > "$t/bad.out"; then echo "FAIL: bad site passed"; return 1; fi
  local want
  for want in 'script in index.html' 'loads from another origin: index.html' 'loads from another origin: other.html' 'missing file: /evidence/missing.txt' \
    'personal path or address in site.css' 'not allowed in the site: notes.json' 'dotfile: .env'; do
    grep -q -F "$want" "$t/bad.out" || { echo "FAIL: audit did not report: $want"; cat "$t/bad.out"; return 1; }
  done
  echo "self-test OK: the audit passes a clean site and reports 6 kinds of problem"
}

dry=0 dirty_ok=0
for a in "$@"; do
  case "$a" in
    --dry-run) dry=1 ;;
    --allow-dirty) dirty_ok=1 ;;
    --self-test) self_test; exit $? ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done
[[ $dirty_ok == 1 && $dry == 0 ]] && { echo "--allow-dirty is only allowed with --dry-run: deploy committed files." >&2; exit 1; }
if [[ $dirty_ok == 0 && -n "$(git -C "$ROOT" status --porcelain)" ]]; then
  echo "Working tree is not clean; commit first (or use --dry-run --allow-dirty)." >&2; git -C "$ROOT" status --short >&2; exit 1
fi

# 1. Assemble.
rm -rf "$OUT"
mkdir -p "$ASSETS/evidence" "$ASSETS/shots"
cp "$ROOT/site/index.html" "$ROOT/site/site.css" "$ROOT/site/favicon.svg" "$ROOT/site/robots.txt" "$ROOT/site/sitemap.xml" "$ASSETS/"
cp "$ROOT/$SHARE_IMAGE" "$ASSETS/og.png"
for s in "${SHOTS[@]}"; do cp "$ROOT/docs/media/$s.png" "$ASSETS/shots/$s.png"; done
for e in "${EVIDENCE[@]}"; do cp "$ROOT/${e%%:*}" "$ASSETS/evidence/${e#*:}"; done
printf '%s' "$HEADERS" > "$ASSETS/_headers"

mkdir -p "$ASSETS/fonts"
cp "$ROOT"/site/fonts/* "$ASSETS/fonts/"

# 2. Audit the exact folder that is uploaded.
if ! problems="$(audit "$ASSETS")"; then printf 'Upload folder audit FAILED:\n%s\n' "$problems" >&2; exit 1; fi
echo "Upload folder: $(find "$ASSETS" -type f | wc -l | tr -d ' ') files, $(du -sk "$ASSETS" | cut -f1) KB. Audit passed."

# 3. Worker settings (assets only; never *.workers.dev) and deploy.
printf '{"buildContext":{"isPreview":false,"mode":"production"}}\n' > "$OUT/config.json"
printf '{"name":"inkfall","compatibilityDate":"2026-11-01","assets":{"htmlHandling":"auto-trailing-slash","notFoundHandling":"none"},"workersDev":false,"previewUrls":false}\n' \
  > "$OUT/workers/default/worker.config.json"
args=(--yes cf@0.15.0 deploy --prebuilt --mode production)
[[ $dry == 1 ]] && args+=(--dry-run)
(cd "$ROOT" && npx "${args[@]}")
if [[ $dry == 1 ]]; then echo "Dry run finished: nothing was uploaded."; else echo "Deployed $(git -C "$ROOT" rev-parse --short HEAD) to $SITE_URL"; fi
