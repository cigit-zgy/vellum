#!/usr/bin/env bash
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

VISIBILITY="--public"
REPO_NAME="Vellum"
TAG=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --private)
            VISIBILITY="--private"
            shift
            ;;
        --public)
            VISIBILITY="--public"
            shift
            ;;
        --repo-name)
            REPO_NAME="${2:-Vellum}"
            shift 2
            ;;
        --tag)
            TAG="${2:-}"
            shift 2
            ;;
        -h|--help)
            cat <<'HELP'
Usage: ./scripts/publish_github_release.sh [options]

Creates/syncs the Vellum GitHub repository, force-updates main branch and release tag,
and publishes the GitHub Release with self-contained .dmg and .zip artifacts.

Options:
  --public         Create repository as public if not yet created (default)
  --private        Create repository as private if not yet created
  --repo-name NAME Custom GitHub repository name (default: Vellum)
  --tag TAG        Custom release tag (default: v<CFBundleShortVersionString>)
  -h, --help       Show this help message
HELP
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

if ! command -v gh >/dev/null 2>&1; then
    echo "Error: GitHub CLI (gh) is not installed. Install via: brew install gh" >&2
    exit 1
fi

echo "==> [1/4] Verifying GitHub CLI authentication..."
if ! gh auth status >/dev/null 2>&1; then
    echo "GitHub CLI is not authenticated yet. Launching 'gh auth login'..."
    gh auth login
fi

OWNER="$(gh api user -q .login)"
FULL_REPO="${OWNER}/${REPO_NAME}"

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$ROOT_DIR/tmp/build/Vellum.app/Contents/Info.plist" 2>/dev/null || echo "2.16.0")"
if [[ -z "$TAG" ]]; then
    TAG="v${VERSION}"
fi
ARCH="$(uname -m)"

DMG_FILE="$ROOT_DIR/tmp/build/Vellum-${VERSION}-macOS-${ARCH}.dmg"
ZIP_FILE="$ROOT_DIR/tmp/build/Vellum-${VERSION}-macOS-${ARCH}.zip"
NOTES_FILE="$ROOT_DIR/docs/RELEASE_NOTES_${TAG}.md"

if [[ ! -f "$DMG_FILE" ]]; then
    echo "    DMG not found at $DMG_FILE — running ./scripts/package_dmg.sh --skip-build..."
    bash "$ROOT_DIR/scripts/package_dmg.sh" --skip-build
fi

if [[ ! -f "$ZIP_FILE" && -d "$ROOT_DIR/tmp/build/Vellum.app" ]]; then
    echo "    Creating ZIP archive at $ZIP_FILE..."
    ditto -c -k --sequesterRsrc --keepParent "$ROOT_DIR/tmp/build/Vellum.app" "$ZIP_FILE"
fi

echo "==> [2/4] Ensuring GitHub repository ${FULL_REPO} exists..."
if gh repo view "$FULL_REPO" >/dev/null 2>&1; then
    echo "    Repository ${FULL_REPO} found."
else
    echo "    Creating ${VISIBILITY#--} repository ${FULL_REPO}..."
    gh repo create "$FULL_REPO" \
        "$VISIBILITY" \
        --description "Native macOS scientific PDF & graphic asset reader with MinerU Vector-Snap + CoreML DocLayout-YOLO Hover Peek, 300 DPI Multi-Grid Preview, Live Reload & SyncTeX"
fi

REPO_HTTPS_URL="$(gh repo view "$FULL_REPO" --json url -q .url).git"
if git remote get-url origin >/dev/null 2>&1; then
    git remote set-url origin "$REPO_HTTPS_URL"
else
    git remote add origin "$REPO_HTTPS_URL"
fi

echo "==> [3/4] Force-syncing main branch & tag ${TAG} to ${FULL_REPO}..."
if git rev-parse "$TAG" >/dev/null 2>&1; then
    git tag -f -a "$TAG" -m "Vellum ${TAG}"
else
    git tag -a "$TAG" -m "Vellum ${TAG}"
fi

GH_BIN="$(command -v gh)"
git -c credential.helper="!${GH_BIN} auth git-credential" push --force -u origin main
git -c credential.helper="!${GH_BIN} auth git-credential" push --force origin "refs/tags/${TAG}"

echo "==> [4/4] Publishing GitHub Release ${TAG} with self-contained artifacts..."
ASSETS=()
[[ -f "$DMG_FILE" ]] && ASSETS+=("$DMG_FILE")
[[ -f "$ZIP_FILE" ]] && ASSETS+=("$ZIP_FILE")

if [[ "${#ASSETS[@]}" -eq 0 ]]; then
    echo "Error: No release artifacts (.dmg / .zip) found in $ROOT_DIR/tmp/build/" >&2
    exit 1
fi

TITLE="Vellum ${TAG} — Native PSD Quick Look, Compression & Archive Studio, and 300 DPI Hover Peek"
NOTES_ARGS=()
if [[ -f "$NOTES_FILE" ]]; then
    NOTES_ARGS=(--notes-file "$NOTES_FILE")
else
    NOTES_ARGS=(--generate-notes)
fi

if gh release view "$TAG" --repo "$FULL_REPO" >/dev/null 2>&1; then
    gh release upload "$TAG" "${ASSETS[@]}" --clobber --repo "$FULL_REPO"
    gh release edit "$TAG" --title "$TITLE" "${NOTES_ARGS[@]}" --repo "$FULL_REPO"
else
    gh release create "$TAG" "${ASSETS[@]}" \
        --title "$TITLE" \
        "${NOTES_ARGS[@]}" \
        --target main \
        --repo "$FULL_REPO"
fi

RELEASE_URL="$(gh release view "$TAG" --repo "$FULL_REPO" --json url -q .url)"
REPO_WEB_URL="$(gh repo view "$FULL_REPO" --json url -q .url)"

echo ""
echo "============================================================"
echo "  GitHub Repository & Release Published!"
echo "  Repo    : $REPO_WEB_URL"
echo "  Release : $RELEASE_URL"
echo "  Assets  : $(basename "${ASSETS[0]}")${ASSETS[1]:+, $(basename "${ASSETS[1]}")}"
echo "============================================================"
