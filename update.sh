#!/usr/bin/env bash
set -euo pipefail

UPSTREAM_REPO="jqssun/android-titanium-browser"
EXPECTED_PKG="io.github.jqssun.helium"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

TAG=""
DRY_RUN=false
PRUNE_HISTORY=false
DO_COMMIT=false
FORCE=false

usage() {
    cat <<'EOF'
Usage: ./update.sh [OPTIONS]

Download, attest-verify, inspect, and stage Titanium Browser prebuilt APKs.

Options:
  --tag <tag>       Upstream release tag (default: latest release)
  --dry-run         Print resolved version and asset URLs without downloading
  --force           Re-download even if VERSION already matches target tag
  --commit          Commit updated APKs, VERSION, and SHA256SUMS with git commit -s
  --prune-history   Reset current branch to a single orphan commit (requires force-push;
                    to reclaim remote GitHub LFS storage quota, delete and recreate
                    the repository or contact GitHub Support)
  -h, --help        Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --tag)
            TAG="${2:?--tag requires a value}"
            shift 2
            ;;
        --dry-run)
            DRY_RUN=true
            shift
            ;;
        --prune-history)
            PRUNE_HISTORY=true
            shift
            ;;
        --commit)
            DO_COMMIT=true
            shift
            ;;
        --force)
            FORCE=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

for cmd in curl jq gh sha256sum; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "Missing required command: $cmd" >&2
        exit 1
    fi
done

cd "$SCRIPT_DIR"

API_URL="https://api.github.com/repos/${UPSTREAM_REPO}/releases"
if [[ -n "$TAG" ]]; then
    API_URL="${API_URL}/tags/${TAG}"
else
    API_URL="${API_URL}/latest"
fi

CURL_AUTH_ARGS=()
if [[ -n "${GH_TOKEN:-${GITHUB_TOKEN:-}}" ]]; then
    CURL_AUTH_ARGS=(-H "Authorization: Bearer ${GH_TOKEN:-${GITHUB_TOKEN:-}}")
fi

RELEASE_JSON="$(curl -fsSL "${CURL_AUTH_ARGS[@]}" "$API_URL")"
TARGET_TAG="$(jq -r '.tag_name // empty' <<<"$RELEASE_JSON")"
if [[ -z "$TARGET_TAG" ]]; then
    echo "Failed to resolve release tag from ${API_URL}" >&2
    exit 1
fi

ARM64_NAME="$(jq -r '.assets[] | select(.name | test("-arm64-v8a\\.apk$")) | .name' <<<"$RELEASE_JSON" | head -n1)"
ARM64_URL="$(jq -r '.assets[] | select(.name | test("-arm64-v8a\\.apk$")) | .browser_download_url' <<<"$RELEASE_JSON" | head -n1)"
ARM_NAME="$(jq -r '.assets[] | select(.name | test("-armeabi-v7a\\.apk$")) | .name' <<<"$RELEASE_JSON" | head -n1)"
ARM_URL="$(jq -r '.assets[] | select(.name | test("-armeabi-v7a\\.apk$")) | .browser_download_url' <<<"$RELEASE_JSON" | head -n1)"

if [[ -z "$ARM64_URL" || -z "$ARM_URL" ]]; then
    echo "Release ${TARGET_TAG} is missing arm64-v8a or armeabi-v7a APK assets" >&2
    exit 1
fi

CURRENT_TAG=""
if [[ -f VERSION ]]; then
    CURRENT_TAG="$(tr -d '[:space:]' < VERSION)"
fi

echo "Current version: ${CURRENT_TAG:-none}"
echo "Target version:  ${TARGET_TAG}"

if [[ "$DRY_RUN" == true ]]; then
    echo "arm64 asset: ${ARM64_NAME} (${ARM64_URL})"
    echo "arm asset:   ${ARM_NAME} (${ARM_URL})"
    exit 0
fi

if [[ "$CURRENT_TAG" == "$TARGET_TAG" && "$FORCE" == false && "$PRUNE_HISTORY" == false ]]; then
    echo "Already up to date at ${TARGET_TAG}."
    exit 0
fi

TMPDIR_WORK="$(mktemp -d "${SCRIPT_DIR}/.tmp.XXXXXX")"
cleanup() {
    rm -rf "$TMPDIR_WORK"
}
trap cleanup EXIT

download_asset() {
    local name="$1"
    local url="$2"
    local dest="$3"
    echo "Downloading ${name}..."
    curl -fSL --retry 3 -o "$dest" "$url"
}

ARM64_TMP="${TMPDIR_WORK}/${ARM64_NAME}"
ARM_TMP="${TMPDIR_WORK}/${ARM_NAME}"

download_asset "$ARM64_NAME" "$ARM64_URL" "$ARM64_TMP"
download_asset "$ARM_NAME" "$ARM_URL" "$ARM_TMP"

echo "Verifying GitHub build provenance attestations..."
gh attestation verify "$ARM64_TMP" -R "$UPSTREAM_REPO"
gh attestation verify "$ARM_TMP" -R "$UPSTREAM_REPO"

inspect_apk() {
    local apk_path="$1"
    local expected_abi="$2"

    if command -v aapt2 >/dev/null 2>&1; then
        local badging
        badging="$(aapt2 dump badging "$apk_path")"
        if ! grep -q "package: name='${EXPECTED_PKG}'" <<<"$badging"; then
            echo "Unexpected package name in ${apk_path} (expected ${EXPECTED_PKG})" >&2
            exit 1
        fi
        if ! grep -E "^native-code:" <<<"$badging" | grep -q "'${expected_abi}'"; then
            echo "Expected native-code '${expected_abi}' not found in ${apk_path}" >&2
            grep -E "^native-code:" <<<"$badging" >&2 || true
            exit 1
        fi
        echo "[aapt2] ${apk_path} (${expected_abi}): $(grep -E "^package:" <<<"$badging" | head -n1)"
        aapt2 dump xmltree --file AndroidManifest.xml "$apk_path" \
            | grep -A3 -E "E: uses-library|E: uses-native-library|extractNativeLibs" || true
    else
        echo "[warn] aapt2 not found; skipping AndroidManifest inspection for ${apk_path}"
    fi

    if command -v unzip >/dev/null 2>&1 && command -v readelf >/dev/null 2>&1; then
        local so_dir="${TMPDIR_WORK}/so_${expected_abi}"
        mkdir -p "$so_dir"
        if unzip -q -j "$apk_path" "lib/${expected_abi}/*.so" -d "$so_dir" 2>/dev/null; then
            local so_file
            for so_file in "$so_dir"/*.so; do
                [[ -e "$so_file" ]] || continue
                local aligns
                aligns="$(readelf -lW "$so_file" 2>/dev/null | awk '/LOAD/{print $NF}' | sort -u | tr '\n' ' ')"
                echo "[readelf] $(basename "$so_file") (${expected_abi}) LOAD align: ${aligns}"
            done
        fi
    fi
}

inspect_apk "$ARM64_TMP" "arm64-v8a"
inspect_apk "$ARM_TMP" "armeabi-v7a"

mkdir -p prebuilt/arm64 prebuilt/arm
mv -f "$ARM64_TMP" prebuilt/arm64/Titanium.apk
mv -f "$ARM_TMP" prebuilt/arm/Titanium.apk

printf '%s\n' "$TARGET_TAG" > VERSION
sha256sum prebuilt/arm64/Titanium.apk prebuilt/arm/Titanium.apk > SHA256SUMS
sha256sum -c SHA256SUMS

if [[ "$PRUNE_HISTORY" == true ]]; then
    CURRENT_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
    if [[ "$CURRENT_BRANCH" == "HEAD" ]]; then
        CURRENT_BRANCH="main"
    fi
    echo "Resetting ${CURRENT_BRANCH} to a single orphan commit to prune local LFS history..."
    git checkout --orphan _prune_titanium_tmp
    git add -A
    git commit -s -m "Titanium: Update to ${TARGET_TAG}"
    git branch -M _prune_titanium_tmp "$CURRENT_BRANCH"
    echo "Done. Force-push ${CURRENT_BRANCH} to shrink clones (to reclaim remote GitHub LFS quota, delete/recreate the repo or contact GitHub Support)."
elif [[ "$DO_COMMIT" == true ]]; then
    git add prebuilt/arm64/Titanium.apk prebuilt/arm/Titanium.apk VERSION SHA256SUMS
    git commit -s -m "Titanium: Update to ${TARGET_TAG}"
fi
