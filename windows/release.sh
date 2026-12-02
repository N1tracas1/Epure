#!/bin/bash
# Fabrique une version d’Épure pour Windows, depuis le Mac : ./release.sh 1.1.0
# Résultat dans Releases/ : Setup.exe (à donner aux gens), Epure-win-Portable.zip, et les paquets de mise à jour.
set -euo pipefail
version=${1:?"Indique le numéro de version, par exemple : ./release.sh 1.1.0"}
cd "$(dirname "$0")"
export DOTNET_ROOT=~/.dotnet
dotnet=~/.dotnet/dotnet
vpk=~/.dotnet/tools/vpk
repo=$(sed -n 's/.*Repository = "\(.*\)";/\1/p' Epure/Core/Updates.cs)

# Repartir de zéro : les versions déjà publiées sont retéléchargées juste après.
rm -rf build Releases
"$dotnet" publish Epure -c Release -r win-x64 --self-contained -p:Version="$version" -p:DebugType=none -o build

# Versions déjà publiées : vpk en tire des mises à jour partielles (plus petites). Rien à récupérer la première fois.
"$vpk" download http --channel win --url "$repo/releases/latest/download/" -o Releases || echo "Aucune version publiée sur $repo pour l’instant."

"$vpk" "[win]" pack --packId Epure --packVersion "$version" --packDir build --mainExe Epure.exe \
  --packTitle "Épure" --icon Epure/Assets/epure.ico -o Releases

echo
echo "Prêt : Releases/Epure-win-Setup.exe"
echo "Pour publier sur GitHub (après gh auth login) :"
echo "  DOTNET_ROOT=~/.dotnet ~/.dotnet/tools/vpk upload github --channel win --repoUrl $repo -o Releases --publish --tag v$version --targetCommitish feat/windows --token \"\$(gh auth token)\""
