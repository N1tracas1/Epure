# Épuré

App macOS (SwiftUI) pour faire de la place sur son Mac et surveiller ses performances, en langage simple. Tout reste sur le Mac : aucune donnée n’est envoyée.

## Lancer

```sh
cd ~/Epure
./build-app.sh
open outputs/Epure.app
```

Si l’app est déjà ouverte, la quitter avant de relancer.

## Ce que fait l’app

| Rubrique | Ce qu’elle fait | Niveau |
| --- | --- | --- |
| Accueil | Espace disque, résumé processeur/mémoire, bouton « Analyser mon Mac » puis « Nettoyer » pour les fichiers inutiles. | — |
| Performances | Processeur et mémoire en direct (courbe sur 2 min), pression mémoire, apps les plus gourmandes (processus auxiliaires regroupés sous leur app) avec bouton « Quitter ». | — |
| Fichiers inutiles | Caches de `~/Library/Caches` et `~/.cache` (avec le vrai nom de l’app) + journaux de plus de 30 jours et 20 Mo. Cochés d’office, sauf ceux d’Apple. | Sans risque |
| Gros fichiers | Fichiers au-dessus d’un seuil réglable (100 Mo à 5 Go) dans Téléchargements, Documents et Bureau. | À vérifier |
| Doublons | Copies identiques (SHA-256) au-dessus d’un seuil réglable ; le plus ancien est gardé. | À vérifier |
| Applications | Apps tierces avec leurs fichiers laissés dans `~/Library`, chacun décochable ; date de dernière ouverture. Apps Apple exclues. | À vérifier |
| Démarrage | Agents de `~/Library/LaunchAgents` ; arrêtés (`launchctl bootout`) avant d’être retirés. | Prudence |
| Corbeille | Contenu et vidage définitif. | Définitif |

Règles de sécurité : rien n’est supprimé sans sélection et confirmation ; tout passe par la corbeille, sauf le vidage de la corbeille. Chaque ligne a un bouton « Afficher dans le Finder ». Les seuils et le tri (taille, nom, ancienneté) sont mémorisés.

## Organisation du code

- `EpureApp.swift` : rubriques, navigation, alertes
- `AppModel.swift` : analyses, sélection, actions
- `DiskScanner.swift` : scans du disque (en arrière-plan)
- `SystemMonitor.swift` : mesures processeur / mémoire / processus
- `HomeView.swift`, `ModuleView.swift`, `PerformanceView.swift` : écrans
- `FolderAccessOnboarding.swift` : demande d’accès aux dossiers au premier lancement
- `scripts/make-icon.swift` : génère `Resources/AppIcon.icns`
