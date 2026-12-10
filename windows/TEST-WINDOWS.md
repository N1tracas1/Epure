# Essai d’Épure sur un PC Windows

Copie `Epure-win-Setup.exe` sur le PC (clé USB, OneDrive…) et double-clique dessus : il s’installe dans ton dossier utilisateur, sans droits d’administrateur, avec un raccourci sur le Bureau et dans le menu Démarrer.
Au premier lancement, SmartScreen bloque l’installateur (il n’est pas signé) : « Informations complémentaires » → « Exécuter quand même ». Si « Contrôle intelligent des applications » (Windows 11) est activé, il bloque Épure sans recours (« Une stratégie de contrôle d’application a bloqué ce fichier ») : le désactiver dans Sécurité Windows → Contrôle d’applications et de navigateurs, ou signer l’installateur.
Ensuite, à chaque lancement, Windows demande d’autoriser l’app à apporter des modifications (éditeur inconnu) : réponds « Oui ».

Note ce qui cloche (capture d’écran + rubrique) : je corrige ensuite.

## Avant de commencer

- [ ] Pour tester les suppressions sans risque, crée `Téléchargements\essai-epure.zip` et un dossier `Téléchargements\essai-epure` à côté (archive « déjà décompressée »).
- [ ] Ne coche rien d’important : tout part à la corbeille, mais autant ne pas avoir à la fouiller.

## Général

- [ ] La fenêtre s’ouvre, « Épure » s’écrit avec son accent, les icônes s’affichent.
- [ ] Thème clair et sombre de Windows : l’app suit, tout reste lisible.
- [ ] Langue : passer en English, relancer, tout est en anglais ; revenir en Automatique.
- [ ] Premier lancement : trois questions (en fond, alerte disque, analyse régulière). « Passer » ne change rien ; « Terminer » applique les réponses, visibles dans Automatique. Elles ne reviennent plus au lancement suivant.

## Accueil

- [ ] L’anneau donne l’espace libre du disque C: (comparer avec l’Explorateur).
- [ ] Processeur et mémoire bougent ; le lien ouvre Performances.
- [ ] « Analyser mon PC » : la progression avance, puis chaque carte affiche un résultat.

## Faire de la place

- [ ] Fichiers inutiles : les caches de navigateurs ouverts ne sont pas cochés. Le lien « Fichiers système » mène à la nouvelle rubrique.
- [ ] Fichiers système : les tailles ressemblent à celles du Nettoyage de disque de Windows (`cleanmgr`, « Nettoyer les fichiers système »). « Ancienne version de Windows » et « Veille prolongée » ne sont pas cochées.
- [ ] Fichiers système : la confirmation est rouge et dit « supprimés définitivement ». Nettoyer « Mises à jour téléchargées » et « Fichiers temporaires de Windows » : le bandeau annonce la place libérée, la liste se met à jour, Windows Update marche toujours (Paramètres > Windows Update > Rechercher des mises à jour).
- [ ] Sans droits d’administrateur : « Nettoyer » dans Fichiers système affiche « Relancer en administrateur » ; le bouton demande l’accord de Windows puis rouvre Épure sur Fichiers système.
- [ ] Fichiers système (seulement si tu n’en as plus besoin) : nettoyer la veille prolongée fait disparaître `C:\hiberfil.sys` ; `powercfg /h on` dans un terminal administrateur la remet.
- [ ] Gros fichiers, Doublons : les tailles et dates sont plausibles ; « Afficher dans l’Explorateur » sélectionne le bon fichier.
- [ ] Téléchargements : `essai-epure.zip` est proposé (archive déjà décompressée) → le mettre à la corbeille, confirmer, vérifier qu’il est dans la corbeille de Windows.
- [ ] Développement : seulement si des outils (npm, NuGet…) sont installés.
- [ ] Boîte mail (avec Outlook classique et un compte) : « Analyser ma boîte mail ». Si Outlook demande d’autoriser l’accès aux adresses, accepter. Les nombres par catégorie sont plausibles ; « Se désabonner » ouvre la page dans le navigateur ; mettre un message de test à la corbeille : il est dans les Éléments supprimés d’Outlook ; « Archiver » le met dans le dossier Archives (ou signale qu’il n’y en a pas). Sans Outlook classique : message « Outlook classique introuvable ».
- [ ] Photos semblables : « Analyser mes photos » sur ton dossier Images. Les rafales forment des groupes, la photo suggérée est la plus nette ; changer « Ressemblance » refait les groupes aussitôt. Les photos tournées (prises en portrait) s’affichent droites. « Agrandir » montre la photo en grand. Mettre une photo de test à la corbeille : elle est dans la corbeille de Windows. Les fichiers OneDrive « disponibles en ligne seulement » ne sont pas téléchargés pendant l’analyse.

## Applications

- [ ] La liste correspond à « Applications installées » des Paramètres (sans les composants de Windows).
- [ ] Désinstaller une petite app sans importance : son désinstalleur s’ouvre, Épure attend, puis met ses fichiers liés cochés à la corbeille. « Arrêter d’attendre » fonctionne si on ferme le désinstalleur.
- [ ] Restes d’apps : rien n’est coché d’office ; aucun dossier d’une app encore installée.
- [ ] Démarrage : désactiver puis réactiver un programme ; vérifier dans le Gestionnaire des tâches (onglet Applications de démarrage) que l’état suit.
- [ ] Démarrage : même essai sur un programme « pour tous les utilisateurs » (il doit maintenant se désactiver aussi).
- [ ] Démarrage, liste « Tâches planifiées » : aucune tâche de Microsoft ; désactiver puis réactiver une tâche, vérifier dans le Planificateur de tâches. Une tâche de mise à jour (Google, Adobe…) demande confirmation avant d’être désactivée.
- [ ] Démarrage, liste « Services » : aucun service de Windows, de pilote (Intel, Realtek, NVIDIA…) ni d’antivirus. Couper un service demande confirmation ; dans services.msc, il passe en « Manuel » (jamais « Désactivé ») et reste démarré. Le réactiver le remet exactement comme avant (« Automatique » ou « Automatique (début différé) »).
- [ ] Démarrage, liste « Extensions » : les extensions de Chrome, Edge et Firefox, avec leur état. « Gérer… » ouvre le navigateur et un message dit de coller l’adresse : Ctrl+V dans la barre d’adresse mène à la page de l’extension.
- [ ] Désinstaller : le désinstalleur s’ouvre sans nouvelle demande d’autorisation de Windows.

## Corbeille

- [ ] On y retrouve `essai-epure.zip` → « Remettre à leur place » le remet dans Téléchargements.
- [ ] « Vider la corbeille » demande confirmation (seulement si tu veux vraiment la vider).

## Mon PC

- [ ] Carte du disque : les blocs s’ouvrent au clic, le fil d’Ariane permet de remonter.
- [ ] Performances : la liste se met à jour toutes les 2 secondes ; « Quitter » ferme proprement une app (le Bloc-notes, par exemple).
- [ ] Performances : Bloc-notes avec du texte non enregistré → « Quitter » fait apparaître sa question « Enregistrer ? » ; après 5 secondes, « Forcer l’arrêt » apparaît. Il demande confirmation (en rouge) puis arrête le Bloc-notes sans enregistrer.
- [ ] Performances : une app qui reste près de l’horloge (Discord, Steam, Teams…) → « Quitter », puis « Forcer l’arrêt » l’arrête vraiment.
- [ ] Performances : cocher « Inclure les services de Windows » — aucun bouton sur svchost, l’Explorateur, Windows Defender ou les autres processus de Windows.
- [ ] Sécurité : les protections correspondent à Sécurité Windows ; « Activer… » ouvre le bon réglage.
- [ ] Sécurité : « Analyse rapide » lance Microsoft Defender, « Arrêter » l’interrompt.
- [ ] Programmes au démarrage : rien d’alarmant sur un PC sain (au plus des « à surveiller » que tu reconnais).

## Automatique

- [ ] Activer « Garder Épure actif près de l’horloge » : l’icône d’Épure apparaît près de l’horloge ; le Planificateur de tâches contient une tâche « Epure » (absente de la page Démarrage).
- [ ] Fermer la fenêtre : la première fois, un message en bas à droite dit qu’Épure reste actif. Clic sur l’icône → la fenêtre revient ; clic droit → « Quitter » l’arrête.
- [ ] Fermer la session puis la rouvrir : Épure démarre sans fenêtre (icône seulement), sans demande d’administrateur.
- [ ] Relancer Épure alors qu’il tourne déjà : la fenêtre existante revient, pas de deuxième Épure.
- [ ] Désactiver l’interrupteur : la tâche « Epure » disparaît du Planificateur ; fermer la fenêtre arrête Épure.
- [ ] Choisir « Moins de 50 Go libres » (si le disque en a moins) : dans la minute, message « Disque presque plein » ; pas de deuxième message le même jour.
- [ ] Programmer « Fichiers inutiles » chaque jour, puis dans `%APPDATA%\Epure\settings.json` reculer `LastRun` de deux jours et relancer Épure : fenêtre cachée ou en arrière-plan, message « Nettoyage prêt » ; « Voir » ouvre la rubrique, rien n’a été supprimé.

## Installation et mises à jour

- [ ] Après l’installation, Épure s’ouvre tout seul après la fenêtre « Autoriser » ; refuser cette fenêtre ferme Épure sans erreur.
- [ ] Automatique → « Mises à jour » affiche la version (1.1.0) et « Rechercher maintenant » répond « Épure est à jour » (une fois la version publiée sur GitHub).
- [ ] Quand une version plus récente est publiée : « Rechercher maintenant » la télécharge, puis « Redémarrer maintenant » relance Épure dans la nouvelle version (une fenêtre « Autoriser »).
- [ ] « Garder Épure actif près de l’horloge » marche toujours après une mise à jour (la tâche « Epure » pointe sur `%LOCALAPPDATA%\Epure\current\Epure.exe`).
- [ ] Paramètres → Applications : « Épure » se désinstalle ; tes réglages restent dans `%APPDATA%\Epure`. Avant de désinstaller, coupe « Garder Épure actif près de l’horloge » (sinon la tâche « Epure » reste dans le Planificateur).

