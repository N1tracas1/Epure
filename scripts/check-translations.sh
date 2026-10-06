#!/bin/bash
# Vérifie les traductions : chaque texte du code est traduit dans chaque langue, avec les mêmes variables.
# Usage : ./scripts/check-translations.sh   (code de sortie ≠ 0 s’il manque quelque chose)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

for file in "$ROOT"/Resources/*.lproj/*; do
  plutil -lint "$file" >/dev/null || { echo "Fichier invalide : $file"; exit 1; }
done

# Le compilateur liste toutes les chaînes localisables (Text("…"), String(localized: "…")…).
mkdir -p "$ROOT/build/ModuleCache"
swiftc -parse-as-library -target arm64-apple-macosx14.0 -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
  -module-cache-path "$ROOT/build/ModuleCache" -wmo -module-name Epure \
  -emit-localized-strings -emit-localized-strings-path "$WORK" -c -o "$WORK/out.o" "$ROOT"/Sources/Epure/*.swift

python3 - "$WORK" "$ROOT/Resources" <<'EOF'
import glob, json, plistlib, re, subprocess, sys

work, resources = sys.argv[1], sys.argv[2]
keys = set()
for path in glob.glob(f'{work}/*.stringsdata'):
    for entries in json.load(open(path))['tables'].values():
        keys.update(e['key'] for e in entries)
keys.discard('')

def specifiers(text):
    return sorted(re.findall(r'%(?:lld|@)', re.sub(r'%#@\w+@', '%lld', text)))

def load_strings(path):
    data = subprocess.run(['plutil', '-convert', 'json', '-o', '-', path], capture_output=True, check=True).stdout
    return json.loads(data)

problems = 0
for lproj in sorted(glob.glob(f'{resources}/*.lproj')):
    language = lproj.rsplit('/', 1)[1].split('.')[0]
    if language == 'fr':  # langue source : les clés sont déjà les textes français
        continue
    strings = load_strings(f'{lproj}/Localizable.strings')
    plurals = plistlib.load(open(f'{lproj}/Localizable.stringsdict', 'rb'))
    missing = sorted(k for k in keys if k not in strings and k not in plurals)
    for key in missing:
        print(f'[{language}] non traduit : {key}')
    for key, value in strings.items():
        if key in keys and specifiers(key) != specifiers(value):
            print(f'[{language}] variables différentes : {key!r} → {value!r}')
            problems += 1
    problems += len(missing)
    print(f'{language} : {len(keys) - len(missing)}/{len(keys)} textes traduits')

sys.exit(1 if problems else 0)
EOF
echo "Traductions : tout est en ordre."
