#!/usr/bin/env bash
# Called by Xcode for both CocoaPods and Swift Package Manager builds.
set -euo pipefail
root="$(cd "$SRCROOT/.." && pwd)"
dest="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
mkdir -p "$dest"
for kind in pdf text sheet word slide archive; do
  name="lib${kind}_ffi.dylib"
  pkg="$root/packages/flutter_${kind}_core"
  src="$pkg/macos/Frameworks/$name"
  if [[ ! -f "$src" ]] || [[ -n "$(find "$pkg/rust/crates" "$root/packages/doc_common/crates" \
       -type f \( -name '*.rs' -o -name Cargo.toml \) -newer "$src" -print)" ]]; then
    echo "error: Missing or stale $name. Run bash scripts/build_libs.sh macos --with-pdf." >&2
    exit 1
  fi
  for arch in $ARCHS; do
    lipo "$src" -verify_arch "$arch"
  done
  cp -f "$src" "$dest/$name"
  if [[ "${CODE_SIGNING_ALLOWED:-YES}" == YES ]]; then
    codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$dest/$name"
  fi
done
