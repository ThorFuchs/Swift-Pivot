#!/usr/bin/env bash
# Builds the DocC documentation of the three products from the compiler's
# symbol graphs and the catalogs in Sources/<Module>/<Module>.docc. Warnings
# (an unresolved link, a missing topic) and public declarations without a
# documentation comment fail the build.
#
# Usage: Scripts/Docs/docs.sh OUT
# OUT gets one <Module>.doccarchive per product, and modules.txt with their names.
#
# Optional environment, used by site.sh:
#   DOCS_SOURCE        another checkout to document, such as a release tag.
#   DOCS_HOSTING_BASE  the site's path prefix, such as Swift-Pivot. Each
#                      archive is then served from <prefix>/<Module>/.
#   DOCS_SOURCE_URL    a GitHub blob URL of the documented commit; symbol
#                      pages then link to their declaration.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
out="${1:?usage: docs.sh OUT}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
source_dir="$(cd "${DOCS_SOURCE:-$repo}" && pwd)"
cd "$source_dir"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

docc=(docc)
if [[ "$(uname -s)" == "Darwin" ]]; then docc=(xcrun docc); fi

# The adapters are empty without their traits. Releases before 1.1 have no PivotColumnar.
modules=(Pivot PivotStatistics PivotSQLite) traits=SQLite
if [[ -d Sources/PivotColumnar ]]; then modules+=(PivotColumnar) traits+=,Columnar; fi
log="$(swift package --traits "$traits" dump-symbol-graph --minimum-access-level public 2>&1)" || { echo "$log"; exit 1; }
graphs="$(sed -n 's/^Files written to //p' <<<"$log" | tail -1)"
[[ -d "$graphs" ]] || { echo "$log"; echo "error: no symbol graphs" >&2; exit 1; }

: > "$out/modules.txt"
for module in "${modules[@]}"; do
    python3 - "$graphs/$module.symbols.json" <<'EOF'
import json, sys
symbols = json.load(open(sys.argv[1]))['symbols']
missing = ['.'.join(s['pathComponents']) for s in symbols if 'location' in s and not s.get('docComment')]
if missing:
    sys.exit('error: without a documentation comment: ' + ', '.join(missing))
EOF
    options=()
    if [[ -n "${DOCS_HOSTING_BASE:-}" ]]; then
        options+=(--transform-for-static-hosting --hosting-base-path "$DOCS_HOSTING_BASE/$module")
    fi
    if [[ -n "${DOCS_SOURCE_URL:-}" ]]; then
        options+=(--source-service github --source-service-base-url "$DOCS_SOURCE_URL" --checkout-path "$source_dir")
    fi
    mkdir -p "$work/$module"
    cp "$graphs/$module".symbols.json "$work/$module/"
    cp "$graphs/$module"@*.symbols.json "$work/$module/" 2>/dev/null || true
    echo "== $module"
    "${docc[@]}" convert "Sources/$module/$module.docc" \
        --fallback-display-name "$module" --fallback-bundle-identifier "swift-pivot.$module" \
        --additional-symbol-graph-dir "$work/$module" \
        --output-path "$out/$module.doccarchive" \
        ${options[@]+"${options[@]}"} \
        --warnings-as-errors
    echo "$module" >> "$out/modules.txt"
done
echo "documentation in $out"
