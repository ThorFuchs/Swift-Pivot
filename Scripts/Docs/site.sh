#!/usr/bin/env bash
# Builds and checks the documentation site for one source checkout.
#
#   bash Scripts/Docs/site.sh --out DIR [--source DIR] [--mode preview|release]
#        [--tag TAG --release-url URL --release-date ISO8601] [--external]
#
# The scripts and the page come from this checkout (the tooling); the package
# that is documented comes from --source, by default this checkout.
#
# Steps, each with the source's own code:
#   1. Scripts/Docs/docs.sh builds one DocC archive per product.
#   2. Examples/QuickStart is built against the source. It computes the page's tables.
#   3. Scripts/Docs/site.py assembles the site, Scripts/Docs/check-site.py checks it.
#
# Preview locally:  bash Scripts/Docs/site.sh --out /tmp/site
#                   python3 Scripts/Docs/serve.py /tmp/site
set -euo pipefail

tooling="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source_dir="$tooling"
out=""
mode="preview"
tag=""
release_url=""
release_date=""
external=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --out) out="$2"; shift 2 ;;
        --source) source_dir="$2"; shift 2 ;;
        --mode) mode="$2"; shift 2 ;;
        --tag) tag="$2"; shift 2 ;;
        --release-url) release_url="$2"; shift 2 ;;
        --release-date) release_date="$2"; shift 2 ;;
        --external) external="--external"; shift ;;
        *) echo "unknown option $1" >&2; exit 2 ;;
    esac
done
[[ -n "$out" ]] || { echo "usage: site.sh --out DIR [options]" >&2; exit 2; }
source_dir="$(cd "$source_dir" && pwd)"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

sha="$(git -C "$source_dir" rev-parse HEAD)"
tooling_sha="$(git -C "$tooling" rev-parse HEAD)"
echo "== Documenting $source_dir at $sha ($mode) with the tooling at $tooling_sha"
swift --version 2>&1 | head -1

echo "== 1. DocC archives"
DOCS_SOURCE="$source_dir" DOCS_HOSTING_BASE="Swift-Pivot" \
    DOCS_SOURCE_URL="https://github.com/ThorFuchs/Swift-Pivot/blob/$sha" \
    bash "$tooling/Scripts/Docs/docs.sh" "$work/archives"

echo "== 2. Examples/QuickStart against the source"
mkdir "$work/quickstart"
cp -R "$tooling/Examples/QuickStart/Sources" "$work/quickstart/"
sed "s|path: \"../..\"|path: \"$source_dir\"|" "$tooling/Examples/QuickStart/Package.swift" > "$work/quickstart/Package.swift"
grep -qF "path: \"$source_dir\"" "$work/quickstart/Package.swift" || { echo "the quick start must depend on the package by path" >&2; exit 1; }
swift build --package-path "$work/quickstart"

echo "== 3. Site"
python3 "$tooling/Scripts/Docs/site.py" --tooling "$tooling" --tooling-sha "$tooling_sha" \
    --source "$source_dir" --sha "$sha" --archives "$work/archives" \
    --examples "$(swift build --package-path "$work/quickstart" --show-bin-path)" --out "$out" --mode "$mode" \
    --tag "$tag" --release-url "$release_url" --release-date "$release_date"

modules=Pivot,PivotStatistics,PivotSQLite
[[ -d "$source_dir/Sources/PivotColumnar" ]] && modules+=,PivotColumnar
check=(python3 "$tooling/Scripts/Docs/check-site.py" "$out" --source "$source_dir" --expect-sha "$sha"
       --expect-modules "$modules")
[[ "$mode" == "release" ]] && check+=(--expect-version "${tag#v}")
[[ -n "$external" ]] && check+=("$external")
[[ -n "${GITHUB_STEP_SUMMARY:-}" ]] && check+=(--report "$GITHUB_STEP_SUMMARY")
"${check[@]}"
