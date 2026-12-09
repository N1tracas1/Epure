#!/bin/bash
# Lance tous les tests d’Épure (sur des données fictives) et la vérification des traductions.
# Usage : ./scripts/run-tests.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
SDK="$(xcrun --sdk macosx --show-sdk-path)"
mkdir -p "$ROOT/build/ModuleCache"
compile() { swiftc -parse-as-library -target arm64-apple-macosx14.0 -sdk "$SDK" -module-cache-path "$ROOT/build/ModuleCache" "$@"; }

compile -o "$WORK/mail" "$ROOT/scripts/test-mail-rules.swift" "$ROOT/Sources/Epure/MailCleaner.swift" "$ROOT/Sources/Epure/SystemTools.swift"
"$WORK/mail"

compile -o "$WORK/clam" "$ROOT/scripts/test-clamav-tally.swift" "$ROOT/Sources/Epure/ClamAV.swift" "$ROOT/Sources/Epure/History.swift"
"$WORK/clam"

compile -o "$WORK/photos" "$ROOT/scripts/test-photo-rules.swift" "$ROOT/Sources/Epure/PhotoCleaner.swift" "$ROOT/Sources/Epure/SystemTools.swift"
"$WORK/photos"

# Toutes les sources, sans le point d’entrée de l’app (le test fournit le sien).
mkdir "$WORK/src"
cp "$ROOT"/Sources/Epure/*.swift "$WORK/src/"
sed -i '' 's/^@main$//' "$WORK/src/EpureApp.swift"
compile -o "$WORK/disk" "$ROOT/scripts/test-disk-rules.swift" "$WORK"/src/*.swift
"$WORK/disk"

compile -o "$WORK/automation" "$ROOT/scripts/test-automation.swift" "$WORK"/src/*.swift
"$WORK/automation"

compile -o "$WORK/health" "$ROOT/scripts/test-health.swift" "$WORK"/src/*.swift
"$WORK/health"

"$ROOT/scripts/check-translations.sh"
