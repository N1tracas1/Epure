# épuré

App macOS de nettoyage en SwiftUI, avec une interface terminal moderne : commandes et journal en monospace, résultats en typographie plus grande et chemins en second niveau.

La suite propose neuf modules : aperçu, caches, gros fichiers, désinstallateur, doublons, démarrage, confidentialité, corbeille et maintenance.

## Lancer

```sh
cd ~/Epure
./build-app.sh
open outputs/Epure.app
```

Chaque module lance son scan local en lecture seule. Les résultats restent sur le Mac.

Au premier lancement, Épuré propose de demander l’accès au Bureau, à Documents et à Téléchargements. macOS affiche et mémorise séparément ces choix; ils restent modifiables dans Réglages Système → Confidentialité et sécurité → Fichiers et dossiers. L’accès complet au disque est facultatif et doit être activé manuellement dans les réglages macOS; les fonctions actuelles n’en ont pas besoin.

| Module | Fonction |
| --- | --- |
| Caches | Mesure les dossiers de cache utilisateur. Les éléments sélectionnés vont dans la corbeille. |
| Gros fichiers | Repère les fichiers au-dessus d’un seuil réglable (100 Mo à 5 Go, 512 Mo par défaut) dans Téléchargements, Documents et Bureau. |
| Désinstallateur | Liste les apps tierces dans `/Applications` et `~/Applications`, avec leurs fichiers associés dans `~/Library` (Application Support, Caches, Preferences, Containers, Saved Application State, HTTPStorages, WebKit, Logs; correspondance exacte du nom ou de l’identifiant). Chaque fichier associé est listé avec sa taille et peut être décoché pour être conservé. L’app est datée de sa dernière ouverture (Spotlight). Les apps Apple sont exclues. |
| Doublons | Compare les fichiers au-dessus d’un seuil réglable (1 à 500 Mo, 10 Mo par défaut) par SHA-256 dans les dossiers utilisateur; garde le fichier le plus ancien de chaque groupe. |
| Démarrage | Liste les fichiers plist de `~/Library/LaunchAgents`; un agent mis à la corbeille est d’abord arrêté (`launchctl bootout`); les agents système restent hors périmètre. |
| Confidentialité | Repère les caches de Brave, Opera, Chrome et Firefox; ne lit ni cookies, ni historique, ni mots de passe. |
| Corbeille | Liste les éléments. Le bouton de vidage les supprime définitivement après une confirmation explicite; les éléments protégés sont ignorés et signalés. |
| Maintenance | Repère les journaux utilisateur de plus de 30 jours et 20 Mo; les éléments choisis vont dans la corbeille. |
| Aperçu | Affiche la capacité du disque et le total des caches, gros fichiers et corbeille; chaque catégorie ouvre son module. |

Tous les résultats sont listés et sélectionnables (boutons TOUT / AUCUN) et triables par taille, nom ou date (les plus anciens d’abord). Une barre de progression suit chaque scan. Les seuils et le tri sont mémorisés.

L’icône est générée par `swift scripts/make-icon.swift` (résultat dans `Resources/`).

Commandes de terminal : `help`, `status`, `scan [module]`, `open <module>`, `sort <taille|nom|date>` et `clear`. Les actions de suppression ne sont jamais déclenchées par une commande; elles exigent une sélection et une confirmation dans l’interface. `scan duplicates` peut prendre du temps, car il lit le contenu des fichiers candidats pour comparer leur empreinte. Les fichiers protégés par macOS peuvent être signalés comme inaccessibles.
