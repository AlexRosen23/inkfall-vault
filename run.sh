#!/bin/sh
# One command, one port: seeds the fictional database if it is missing, builds the static UI if it is missing or older
# than its sources, then serves the API, the read-only contract (/health, /capabilities, /runs) and the UI on
# 127.0.0.1:${INKFALL_API_PORT:-5110}. Used by `make serve` and by the Constellation's launcher.
# `make setup` once also downloads the embedding model that dense search needs.
set -eu
cd "$(dirname "$0")"
PORT="${INKFALL_API_PORT:-5110}"
# .venv and web/node_modules are regenerable, so a disk cleanup may have removed them: rebuild them from the lockfiles.
if ! .venv/bin/python -c "import uvicorn, inkfall" >/dev/null 2>&1; then
  echo "run.sh: Python environment missing or incomplete - rebuilding it" >&2
  if ! uv sync --frozen --extra dense >&2; then
    echo "run.sh: could not rebuild .venv - run make setup once" >&2
    exit 1
  fi
fi
if [ ! -f data/inkfall.db ]; then
  .venv/bin/python -m inkfall.seed
fi
newer_source() { find web \( -name node_modules -o -name .next -o -path web/out -o -name next-env.d.ts -o -name '*.tsbuildinfo' \) -prune -o -type f -newer web/out/index.html -print | head -n 1; }
if [ ! -f web/out/index.html ] || [ -n "$(newer_source)" ]; then
  if [ ! -x web/node_modules/.bin/next ] && ! (cd web && npm ci) >&2; then
    echo "run.sh: could not install web/node_modules - run make setup once" >&2
    exit 1
  fi
  (cd web && INKFALL_EXPORT=1 ./node_modules/.bin/next build)
fi
exec .venv/bin/python -m uvicorn inkfall.api:create_app --factory --host 127.0.0.1 --port "$PORT"
