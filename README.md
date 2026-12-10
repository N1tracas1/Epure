# Épure

App macOS (SwiftUI) pour faire de la place sur son Mac et surveiller ses performances, en langage simple. Tout reste sur le Mac : aucune donnée n’est envoyée.

## Lancer

```sh
cd ~/Epure
./build-app.sh
open outputs/Epure.app
```

Si l’app est déjà ouverte, la quitter avant de relancer.

Le script signe l’app avec le certificat « Apple Development » de Xcode s’il existe : macOS garde alors les autorisations d’une compilation à l’autre. Sans certificat, la signature est ad hoc et chaque compilation redemande les autorisations.

## Ce que fait l’app

| Rubrique | Ce qu’elle fait | Niveau |
| --- | --- | --- |
| Accueil | Espace disque, résumé processeur/mémoire, bouton « Analyser mon Mac » puis « Nettoyer » pour les fichiers inutiles. | — |
| Performances | Processeur et mémoire en direct (courbe sur 2 min), pression mémoire, apps les plus gourmandes (processus auxiliaires regroupés sous leur app). Fin de tâche en deux temps : « Quitter » (comme ⌘Q) ; si l’app tourne encore 5 secondes plus tard, « Forcer l’arrêt », confirmé à part. Jamais sur une app de macOS ni sur Épure. | — |
| Automatique | Icône facultative dans la barre des menus (fermer la fenêtre laisse alors Épure actif) et ouverture à la connexion (`SMAppService`). Alerte « disque presque plein » (moins de 5, 10, 20 ou 50 Go libres, une fois par jour au plus). Nettoyages programmés (une rubrique ou l’analyse complète, chaque jour, semaine ou mois) : à l’échéance, si Épure n’est pas au premier plan ni occupé, il analyse puis envoie une notification ; rien n’est supprimé sans confirmation. | Sans risque |
| Sécurité | État des protections de macOS (XProtect, Gatekeeper, SIP, FileVault, pare-feu) avec lien vers le réglage ; vérification des signatures des programmes au démarrage et des apps ; analyse antivirus à la demande avec ClamAV (installable depuis l’app via Homebrew). | — |
| Carte du disque | Ce qui occupe le dossier personnel, en blocs proportionnels (disposition « squarified ») et en liste ; on clique pour descendre dans un dossier, le fil d’Ariane permet de remonter. Taille réellement occupée sur le disque (fichiers seulement dans iCloud comptés à 0). Sans l’« Accès complet au disque », `Containers`, `Group Containers` et les données des simulateurs iOS (`CoreSimulator/Devices`) ne sont pas mesurés (macOS demanderait une autorisation). Lecture seule : rien n’est supprimé depuis la carte. | Sans risque |
| Fichiers inutiles | Caches de `~/Library/Caches` et `~/.cache` (avec le vrai nom de l’app) + journaux de plus de 30 jours et 20 Mo + caches rangés ailleurs (UTM, Microsoft Teams). Cochés d’office : caches d’apps tierces fermées. Jamais cochés : caches d’Apple, d’apps ouvertes, et `~/.cache` (modèles Hugging Face, uv… longs à retélécharger). | Sans risque |
| Gros fichiers | Fichiers au-dessus d’un seuil réglable (100 Mo à 5 Go) dans Téléchargements, Documents et Bureau, plus les sauvegardes d’iPhone et d’iPad du Finder (visibles avec l’« Accès complet au disque ») et les systèmes d’iPhone et d’iPad (`.ipsw`) gardés après une mise à jour (cochés). Les instantanés locaux de Time Machine sont signalés, jamais supprimés : macOS les efface seul. | À vérifier |
| Doublons | Copies identiques (SHA-256) au-dessus d’un seuil réglable ; le plus ancien est gardé. | À vérifier |
| Photos semblables | Trois catégories de l’app Photos. **Semblables** : photos prises à moins d’une minute d’écart et jugées proches par la reconnaissance d’images de macOS (Vision, sur le Mac), avec trois niveaux (quasi identiques, très proches, ressemblantes) qui refont les groupes sans relancer l’analyse ; dans chaque groupe, la favorite, sinon la mieux notée, sinon la plus grande est gardée, les autres cochées. **Captures d’écran** de plus de 30 jours et **vidéos lourdes** (100 Mo ou plus) : rien n’est coché. Aperçu en grand, bouton « Ouvrir dans Photos », taille des originaux. La suppression passe par Photos, qui demande confirmation et garde 30 jours dans « Supprimés récemment ». | À vérifier |
| Téléchargements | Éléments de `~/Downloads` : installeurs (`.dmg`, `.pkg`, `.xip`, `.iso` — cochés après 2 jours), archives déjà décompressées à côté (cochées), et tout ce qui n’a pas été rouvert depuis 3 mois (non coché). Les téléchargements en cours (`.download`, `.crdownload`, `.part`) sont ignorés. | À vérifier |
| Développement | DerivedData, DeviceSupport, aperçus SwiftUI et caches des simulateurs de Xcode ; caches npm, pnpm, Gradle, Cargo, Rustup, Bun, Docker BuildX, Android et une quinzaine d’autres outils (cochés) ; archives Xcode, dépôt Maven, paquets NuGet et Dart (non cochés) ; dossiers recréables des projets sans modification depuis 30 jours — `node_modules`, `target`, `.venv`, `build` de Gradle, `Pods`, `obj`… — seulement si le fichier du projet (`package.json`, `Cargo.toml`…) prouve qu’un outil les recrée (non cochés). | À vérifier |
| Boîte mail | Boîte de réception de tous les comptes de l’app Mail : newsletters (en-tête List-Unsubscribe), non lus de plus de 30 jours, messages de 1 Mo ou plus, messages de plus d’un an, doublons possibles. Recherche, tri, puis archiver, mettre à la corbeille de Mail ou ouvrir la page de désinscription — chaque fois après un récapitulatif. Ne lit jamais le contenu, n’envoie jamais de message, ne supprime rien définitivement. | À vérifier |
| Applications | Désinstallateur complet : l’app (aussi dans un sous-dossier d’`/Applications`, glissée sur la fenêtre ou choisie avec « Choisir une app… ») et tout ce qu’elle a laissé, chaque fichier décochable. Fichiers trouvés par correspondance exacte avec les identifiants de l’app et de ses extensions : réglages, caches, cookies, préférences ByHost, groupes d’apps non partagés, agents et services launchd dont le programme est dans l’app (et leur assistant privilégié). Avant de jeter : l’app est quittée, ses agents arrêtés, son ouverture à la connexion retirée. Containers et Group Containers seulement avec l’accès complet au disque. Apps Apple exclues. Les fichiers protégés ou de `/Library` passent par le Finder, qui demande le mot de passe. Après la désinstallation, les fichiers de réglages qui citent encore l’app (`.zshrc`, `.bash_profile`, config fish, configurations MCP de Claude, Cursor, Windsurf) sont signalés par fichier et numéro de ligne, sans en montrer le contenu ni les modifier. | À vérifier |
| Restes d’apps | Réglages et données d’apps qui ne sont plus installées (`~/Library` : Application Support, Preferences, Saved Application State, HTTPStorages, WebKit, Logs), regroupés par app. Une app est considérée présente si macOS la connaît n’importe où sur le Mac, si elle tourne, ou si l’app dont c’est un assistant est là ; tout fichier modifié depuis moins de 30 jours écarte l’app. Rien n’est coché ; les restes d’un éditeur dont une autre app est installée sont signalés. Caches et Containers exclus. | À vérifier |
| Démarrage | Apps ouvertes à la connexion (retirées de la liste via Événements Système, l’app reste installée) et agents de `~/Library/LaunchAgents` (arrêtés avec `launchctl bootout` puis mis à la corbeille). Les éléments de `/Library/LaunchAgents` et `/Library/LaunchDaemons` sont montrés sans y toucher, avec un lien vers les réglages d’ouverture. Les extensions de Chrome, Edge, Brave et Firefox sont listées en lecture seule : « Gérer… » copie l’adresse de leur page et ouvre le navigateur. Un élément qui lance un programme disparu est marqué « Programme introuvable ». | Prudence |
| Corbeille | macOS interdit aux apps de lister la corbeille : Épure affiche ce qu’il y a mis lui-même (et peut le remettre à sa place). « Vider la corbeille » passe par le Finder. Avec l’« Accès complet au disque », tout le contenu est visible. « Historique » montre tout ce qu’Épure a mis à la corbeille (date, emplacement, taille), gardé sur le Mac seulement (`~/Library/Application Support/Épure/history.json`, 2 000 lignes au plus). | Définitif |

Autorisations macOS : Bureau/Documents/Téléchargements (demandées au premier lancement) ; « Automatisation → Finder » (demandée la première fois qu’Épure vide la corbeille ou retire une app protégée) ; « Automatisation → Mail » (demandée à la première analyse de la boîte mail) ; « Accès complet au disque » facultatif.

Signature : certificat Apple Development avec runtime renforcé (`Resources/Epure.entitlements` : seul droit déclaré, piloter Finder et Mail).

Règles de sécurité : rien n’est supprimé sans sélection et confirmation ; tout passe par la corbeille, sauf le vidage de la corbeille. Chaque ligne a un bouton « Afficher dans le Finder ». Les seuils et le tri (taille, nom, ancienneté) sont mémorisés.

## Langues

Épure parle **français** (langue source et langue par défaut) et **anglais**. Au premier lancement, macOS choisit la première langue préférée de l’utilisateur qu’Épure sait parler, sinon le français. Le choix se change dans **Épure → Réglages… (⌘,)** ou le lien « Langue » en bas de la barre latérale ; il est mémorisé dans les préférences de l’app (clé `AppleLanguages`) et s’applique après redémarrage.

- Les clés de traduction sont les textes français eux-mêmes : si une traduction manque, c’est la phrase française qui s’affiche, jamais une clé technique.
- Traductions : `Resources/<langue>.lproj/Localizable.strings` (textes), `Localizable.stringsdict` (pluriels), `InfoPlist.strings` (textes des demandes d’autorisation macOS).
- Dates, nombres et tailles suivent la langue affichée et la région de macOS.

**Ajouter un texte :** l’écrire en français dans `Text("…")` ou `String(localized: "…")`, puis ajouter sa traduction dans chaque `Localizable.strings` (et dans les `.stringsdict` s’il contient un nombre).

**Ajouter une langue (ex. espagnol `es`) :**
1. copier `Resources/en.lproj` en `Resources/es.lproj` et traduire les valeurs (garder `%@` et `%lld` ; ajouter dans les `.stringsdict` les formes de pluriel de la langue : `one`, `few`, `many`, `other`…) ;
2. ajouter `es` à `CFBundleLocalizations` dans `Info.plist` ;
3. lancer `./scripts/check-translations.sh`, puis `./build-app.sh`. Le sélecteur de langue la propose automatiquement.

**Vérifier :** `./scripts/check-translations.sh` échoue s’il manque une traduction ou si les variables diffèrent.

## Organisation du code

- `EpureApp.swift` : rubriques, navigation, alertes
- `AppModel.swift` : analyses, sélection, actions
- `DiskScanner.swift` : scans du disque (en arrière-plan)
- `SystemMonitor.swift` : mesures processeur / mémoire / processus
- `SystemTools.swift` : lancement des outils du système (`osascript`, `ps`…), ouverture des Réglages Système, fin de tâche
- `SecurityChecks.swift` : protections de macOS et vérification des signatures
- `ClamAV.swift` : installation, signatures et analyse antivirus
- `SecurityView.swift` : écran Sécurité
- `DiskMap.swift` : carte du disque (arbre des tailles, disposition en blocs, écran)
- `LoginItems.swift` : apps ouvertes à la connexion, lues et retirées via Événements Système
- `BrowserExtensions.swift` : extensions des navigateurs (lecture seule)
- `Automation.swift` : page Automatique, barre des menus, alerte disque, nettoyages programmés
- `AppFootprint.swift` : tout ce qu’une app laisse sur le Mac (désinstallation complète)
- `MailCleaner.swift` : analyse et actions sur la boîte mail via l’app Mail (AppleScript), règles de classement
- `MailView.swift` : écran Boîte mail
- `PhotoCleaner.swift` : photos semblables (regroupement, choix de la photo gardée, suppression via Photos) ; `PhotosView.swift` : son écran
- `scripts/test-mail-rules.swift` : test des règles de classement mail (`swiftc -parse-as-library -o /tmp/t scripts/test-mail-rules.swift Sources/Epure/MailCleaner.swift Sources/Epure/SystemTools.swift && /tmp/t`)
- `HomeView.swift`, `ModuleView.swift`, `PerformanceView.swift` : écrans
- `FolderAccessOnboarding.swift` : demande d’accès aux dossiers au premier lancement
- `scripts/run-tests.sh` : lance tous les tests (règles mail, bilan antivirus, fichiers laissés par les apps, tri des téléchargements, restes d’apps, disposition de la carte du disque, fin de tâche, extensions des navigateurs, règles de la page Automatique) et le contrôle des traductions
- `scripts/check-translations.sh` : contrôle des traductions
- `Resources/<langue>.lproj` : traductions
- `scripts/make-icon.swift` : génère `Resources/AppIcon.icns`

## Version Windows

Dans `windows/` : la même app pour Windows 10 et 11, en C# avec Avalonia (.NET 10). Mêmes rubriques. Photos semblables y lit le dossier Images (empreinte d’image calculée sur le PC, la plus nette gardée) et met à la corbeille ; Boîte mail passe par Outlook classique (celui d’Office ou de Microsoft 365 — le nouvel Outlook et l’app Courrier n’ouvrent leur boîte à aucune autre app) et met dans ses Éléments supprimés ; l’antivirus est Microsoft Defender, les programmes au démarrage remplacent les éléments d’ouverture. Tout passe par la corbeille de Windows, après confirmation.

Propre à Windows : **Fichiers système** (mises à jour téléchargées, ancienne version de Windows, vidages mémoire, veille prolongée, supprimés définitivement après confirmation) ; dans **Démarrage**, les tâches planifiées (hors Microsoft, désactivées sans être supprimées), les services d’autres éditeurs (passés en démarrage manuel, jamais désactivés, et remis exactement comme avant), et les extensions de Vivaldi et Opera. La fin de tâche en deux temps, les extensions des navigateurs et la page **Automatique** existent sur les deux versions ; sous Windows, Épure se garde près de l’horloge et se lance à l’ouverture de session sans fenêtre, par sa propre tâche planifiée.

**Optimisation**, sur les deux versions : un bilan de santé en lecture seule (chaque couleur suit une règle affichée, y compris les éléments de démarrage cassés), plus une carte **Entretien** dont chaque action ne part que de son bouton « Appliquer » : vider le cache DNS (sur Mac, macOS demande le mot de passe) ; sur Mac seulement, vider le cache des aperçus (`qlmanage -r cache`) et empêcher le Finder d’écrire des `.DS_Store` sur les disques réseau et USB (réversible, « Rétablir »). L’historique de la corbeille et le signalement des réglages qui citent une app désinstallée (profils PowerShell, PATH de l’utilisateur, configurations MCP) existent aussi sous Windows.

```sh
cd ~/Epure/windows
dotnet run --project Epure          # aperçu sur Mac, sur un faux PC rempli d’exemples (rien n’est modifié)
cd Epure.Tests && dotnet run        # tests des règles et contrôle des traductions
dotnet run shots /tmp/pages [en]    # photo de chaque page, sans fenêtre
cd .. && dotnet publish Epure -c Release -r win-x64 --self-contained -p:PublishSingleFile=true \
  -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true -p:DebugType=none -o publish
```

`windows/release.sh 1.1.0` fabrique depuis le Mac l’installateur `windows/Releases/Epure-win-Setup.exe` (Velopack) : il installe Épure dans le dossier de l’utilisateur, sans droits d’administrateur, et Épure se met ensuite à jour tout seul depuis les versions publiées sur GitHub (`N1tracas1/Epure`, commande affichée à la fin du script, après `gh auth login`). Épure tourne sans droits d’administrateur : son dossier est modifiable par tout programme de la session, l’ouvrir d’office en administrateur donnerait ces droits à qui le modifie. Les actions qui en ont besoin (fichiers système, programmes au démarrage de tous les utilisateurs, services) proposent « Relancer en administrateur », avec l’accord de Windows ; les désinstalleurs demandent eux-mêmes l’accord. Un désinstalleur déclaré pour le seul compte (HKCU) n’est jamais lancé en administrateur, et les fichiers temporaires de Windows et les rapports d’erreurs (dossiers où tout programme peut écrire) sont confiés à l’outil de nettoyage de Windows. L’installateur n’est pas signé : au premier lancement, SmartScreen affiche « Windows a protégé votre ordinateur » → « Informations complémentaires » → « Exécuter quand même ». Si « Contrôle intelligent des applications » (Windows 11) est activé, il bloque Épure sans recours (« Une stratégie de contrôle d’application a bloqué ce fichier ») : le désactiver dans Sécurité Windows → Contrôle d’applications et de navigateurs, ou signer l’installateur. Les traductions sont dans `windows/Epure/Resources/en.json` (texte français → anglais) ; les tests signalent tout texte oublié. Ce qu’il faut vérifier sur un vrai PC : `windows/TEST-WINDOWS.md`.
