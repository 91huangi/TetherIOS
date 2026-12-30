#!/bin/sh
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fetch() {
    code=$(curl --max-time 25 --silent --show-error -o "$tmp/$2" -w "%{http_code} %{content_type}" "https://tethermessenger.io/$1")
    echo "$1   $code"
    case "$code" in "200 $3"*) ;; *) echo "Expected a direct HTTP 200 with $3." >&2; exit 1;; esac
}
fetch .well-known/apple-app-site-association aasa application/json
fetch m page text/html
fetch tether-message.png image image/png
python3 - "$tmp" <<'PY'
import json, sys
from pathlib import Path
p = Path(sys.argv[1])
entries = json.loads((p/'aasa').read_bytes())['applinks']['details']
assert any('5TQT4KPRU7.org.tether.app' in x.get('appIDs',[]) and
           any(y.get('/') == '/m' and not y.get('exclude') for y in x.get('components',[])) for x in entries), "Check the application ID and /m path."
assert 'og:image' in (p/'page').read_text() and (p/'image').read_bytes().startswith(b'\x89PNG'), 'Check the fallback page and its preview image.'
print('Domain files passed. Test the signed build on physical phones next.')
PY
