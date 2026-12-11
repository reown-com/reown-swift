#!/usr/bin/env bash
#
# Bump Yttrium to <version>.
#
#   ./scripts/update-yttrium.sh 0.10.61
#
# - Root Package.swift: sets the `.exact` yttrium version (SDK, Yttrium product only).
# - Example/LocalPackages/YttriumUtilsWrapper: downloads the Utils assets of the same
#   GitHub release (libyttrium-utils.xcframework.zip, its .sha256 and YttriumUtils.swift),
#   checks the zip against the .sha256 with `swift package compute-checksum`, then updates
#   the version, the checksum and the vendored YttriumUtils.swift together. The Swift file
#   and the binary must come from the same release, or the app fails with a uniffi API
#   checksum mismatch.
#
# Reads only release assets, never the git tag. Does not touch reown-swift.podspec:
# its YttriumWrapper pin stays at 0.10.59 (CocoaPods trunk is read-only).
#
# Set SKIP_ZIP_VERIFY=1 to skip downloading the ~450 MB Utils zip; the checksum then
# comes from the .sha256 asset alone (SPM still verifies it when resolving).

set -euo pipefail

VERSION="${1:-}"
if [[ -z "$VERSION" ]]; then
  echo "usage: $0 <yttrium-version>" >&2
  exit 1
fi

REPO="reown-com/yttrium"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ROOT_MANIFEST="$ROOT/Package.swift"
UTILS_DIR="$ROOT/Example/LocalPackages/YttriumUtilsWrapper"
UTILS_MANIFEST="$UTILS_DIR/Package.swift"
UTILS_SWIFT="$UTILS_DIR/Sources/YttriumUtils/YttriumUtils.swift"
BASE_URL="https://github.com/$REPO/releases/download/$VERSION"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fetch() {
  curl --proto '=https' --tlsv1.2 -fsSL --retry 3 -o "$TMP/$1" "$BASE_URL/$1" || {
    echo "error: release $VERSION has no asset '$1'" >&2
    exit 1
  }
}

echo "Fetching YttriumUtils assets from release $VERSION..."
fetch "libyttrium-utils.xcframework.zip.sha256"
fetch "YttriumUtils.swift"

CHECKSUM="$(tr -d '[:space:]' < "$TMP/libyttrium-utils.xcframework.zip.sha256")"
if [[ ! "$CHECKSUM" =~ ^[0-9a-f]{64}$ ]]; then
  echo "error: unexpected .sha256 contents: $CHECKSUM" >&2
  exit 1
fi

if [[ "${SKIP_ZIP_VERIFY:-0}" != "1" ]]; then
  echo "Downloading libyttrium-utils.xcframework.zip to verify its checksum..."
  fetch "libyttrium-utils.xcframework.zip"
  COMPUTED="$(cd "$TMP" && swift package compute-checksum libyttrium-utils.xcframework.zip)"
  if [[ "$COMPUTED" != "$CHECKSUM" ]]; then
    echo "error: checksum mismatch: .sha256 says $CHECKSUM, zip is $COMPUTED" >&2
    exit 1
  fi
fi

# Root Package.swift: yttrium dependency.
sed -i '' -E \
  "s#(\.package\(url: \"https://github.com/reown-com/yttrium\", \.exact\(\")[^\"]+(\"\)\))#\1$VERSION\2#" \
  "$ROOT_MANIFEST"

# Example's YttriumUtilsWrapper package: version, checksum and bindings, together.
sed -i '' -E "s#^(let yttriumUtilsVersion = \")[^\"]+(\")#\1$VERSION\2#" "$UTILS_MANIFEST"
sed -i '' -E "s#^(let yttriumUtilsChecksum = \")[^\"]+(\")#\1$CHECKSUM\2#" "$UTILS_MANIFEST"
cp "$TMP/YttriumUtils.swift" "$UTILS_SWIFT"

grep -q "\.exact(\"$VERSION\")" "$ROOT_MANIFEST" || { echo "error: failed to update $ROOT_MANIFEST" >&2; exit 1; }
grep -q "yttriumUtilsVersion = \"$VERSION\"" "$UTILS_MANIFEST" || { echo "error: failed to update $UTILS_MANIFEST" >&2; exit 1; }
grep -q "yttriumUtilsChecksum = \"$CHECKSUM\"" "$UTILS_MANIFEST" || { echo "error: failed to update checksum in $UTILS_MANIFEST" >&2; exit 1; }

echo "Yttrium $VERSION (Utils checksum $CHECKSUM)."
echo "Next: resolve packages (swift package resolve, and in Xcode for Example/ExampleApp.xcodeproj)"
echo "so both Package.resolved files pick up the new version."
