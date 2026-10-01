# épuré

App macOS de nettoyage en SwiftUI, avec une interface terminal moderne : commandes et journal en monospace, résultats en typographie plus grande et chemins en second niveau.

La suite propose neuf modules : aperçu, caches, gros fichiers, désinstallateur, doublons, démarrage, confidentialité, corbeille et maintenance.

## Lancer

```sh
cd Sources/Epure
./build-app.sh
open ../../outputs/Epure.app
```

Chaque module lance son scan local en lecture seule. Les résultats restent sur le Mac.

Au premier lancement, Épuré propose de demander l’accès au Bureau, à Documents et à Téléchargements. macOS affiche et mémorise séparément ces choix; ils restent modifiables dans Réglages Système → Confidentialité et sécurité → Fichiers et dossiers. L’accès complet au disque est facultatif et doit être activé manuellement dans les réglages macOS; les fonctions actuelles n’en ont pas besoin.

| Module | Fonction |
| --- | --- |
| Caches | Mesure les dossiers de cache utilisateur. Les éléments sélectionnés vont dans la corbeille. |
| Gros fichiers | Repère les fichiers d’au moins 512 Mo dans Téléchargements, Documents et Bureau. |
| Désinstallateur | Liste les apps dans `/Applications` et `~/Applications`; déplace uniquement le bundle `.app` choisi. |
| Doublons | Compare les fichiers d’au moins 10 Mo par SHA-256 dans les dossiers utilisateur; garde une copie par groupe. |
| Démarrage | Liste les fichiers plist de `~/Library/LaunchAgents`; les agents système restent hors périmètre. |
| Confidentialité | Repère les caches de Brave, Opera, Chrome et Firefox; ne lit ni cookies, ni historique, ni mots de passe. |
| Corbeille | Liste les éléments. Le bouton de vidage les supprime définitivement après une confirmation explicite. |
| Maintenance | Repère les journaux utilisateur de plus de 30 jours et 20 Mo; les éléments choisis vont dans la corbeille. |
| Aperçu | Affiche la capacité du disque, les caches, les gros fichiers et l’état de la corbeille. |

Commandes de terminal : `help`, `status`, `scan [module]`, `open <module>` et `clear`. Les actions de suppression ne sont jamais déclenchées par une commande; elles exigent une sélection et une confirmation dans l’interface. `scan duplicates` peut prendre du temps, car il lit le contenu des fichiers candidats pour comparer leur empreinte. Les fichiers protégés par macOS peuvent être signalés comme inaccessibles.
