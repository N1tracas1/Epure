#!/bin/zsh
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$PROJECT_ROOT/build"
APP_BUNDLE="$PROJECT_ROOT/outputs/Epure.app"
SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"

mkdir -p "$APP_BUNDLE/Contents/MacOS" "$BUILD_DIR/ModuleCache"
swiftc -parse-as-library \
  -target arm64-apple-macosx14.0 \
  -sdk "$SDK_PATH" \
  -module-cache-path "$BUILD_DIR/ModuleCache" \
  -framework SwiftUI -framework AppKit \
  -o "$APP_BUNDLE/Contents/MacOS/Epure" \
  "$PROJECT_ROOT"/Sources/Epure/*.swift
cp "$PROJECT_ROOT/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
mkdir -p "$APP_BUNDLE/Contents/Resources"
cp "$PROJECT_ROOT/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
# Traductions : un dossier <langue>.lproj par langue (voir README, « Langues »).
for lproj in "$PROJECT_ROOT"/Resources/*.lproj; do
  rm -rf "$APP_BUNDLE/Contents/Resources/$(basename "$lproj")"
  cp -R "$lproj" "$APP_BUNDLE/Contents/Resources/"
done
xattr -cr "$APP_BUNDLE"
# Signature stable : sans elle, macOS voit chaque recompilation comme une nouvelle app
# et redemande toutes les autorisations (dossiers, Finder, accès complet au disque).
IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/ { print $2; exit }')"
if [ -n "$IDENTITY" ]; then
  # Runtime renforcé : empêche l’injection de code dans Épure (qui détient des autorisations sur Mail, Photos,
  # le Finder et le disque). Exceptions déclarées : piloter le Finder et Mail, lire Photos.
  codesign --force --options runtime --entitlements "$PROJECT_ROOT/Resources/Epure.entitlements" --sign "$IDENTITY" "$APP_BUNDLE"
else
  echo "Aucun certificat Apple trouvé : signature ad hoc (les autorisations seront redemandées après chaque compilation)."
  codesign --force --deep --sign - "$APP_BUNDLE"
fi
xattr -cr "$APP_BUNDLE"
printf 'Application compilée : %s\n' "$APP_BUNDLE"
