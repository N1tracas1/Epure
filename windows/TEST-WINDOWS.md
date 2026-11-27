# Essai d’Épure sur un PC Windows

Copie `publish/Epure.exe` sur le PC (clé USB, OneDrive…) et double-clique dessus. Rien à installer.
Au premier lancement, SmartScreen bloque l’app (elle n’est pas signée) : « Informations complémentaires » → « Exécuter quand même ».

Note ce qui cloche (capture d’écran + rubrique) : je corrige ensuite.

## Avant de commencer

- [ ] Pour tester les suppressions sans risque, crée `Téléchargements\essai-epure.zip` et un dossier `Téléchargements\essai-epure` à côté (archive « déjà décompressée »).
- [ ] Ne coche rien d’important : tout part à la corbeille, mais autant ne pas avoir à la fouiller.

## Général

- [ ] La fenêtre s’ouvre, « Épure » s’écrit avec son accent, les icônes s’affichent.
- [ ] Thème clair et sombre de Windows : l’app suit, tout reste lisible.
- [ ] Langue : passer en English, relancer, tout est en anglais ; revenir en Automatique.

## Accueil

- [ ] L’anneau donne l’espace libre du disque C: (comparer avec l’Explorateur).
- [ ] Processeur et mémoire bougent ; le lien ouvre Performances.
- [ ] « Analyser mon PC » : la progression avance, puis chaque carte affiche un résultat.

## Faire de la place

- [ ] Fichiers inutiles : les caches de navigateurs ouverts ne sont pas cochés. « Nettoyer les fichiers de Windows… » ouvre le Nettoyage de disque.
- [ ] Gros fichiers, Doublons : les tailles et dates sont plausibles ; « Afficher dans l’Explorateur » sélectionne le bon fichier.
- [ ] Téléchargements : `essai-epure.zip` est proposé (archive déjà décompressée) → le mettre à la corbeille, confirmer, vérifier qu’il est dans la corbeille de Windows.
- [ ] Développement : seulement si des outils (npm, NuGet…) sont installés.

## Applications

- [ ] La liste correspond à « Applications installées » des Paramètres (sans les composants de Windows).
- [ ] Désinstaller une petite app sans importance : son désinstalleur s’ouvre, Épure attend, puis met ses fichiers liés cochés à la corbeille. « Arrêter d’attendre » fonctionne si on ferme le désinstalleur.
- [ ] Restes d’apps : rien n’est coché d’office ; aucun dossier d’une app encore installée.
- [ ] Démarrage : désactiver puis réactiver un programme ; vérifier dans le Gestionnaire des tâches (onglet Applications de démarrage) que l’état suit.

## Corbeille

- [ ] On y retrouve `essai-epure.zip` → « Remettre à leur place » le remet dans Téléchargements.
- [ ] « Vider la corbeille » demande confirmation (seulement si tu veux vraiment la vider).

## Mon PC

- [ ] Carte du disque : les blocs s’ouvrent au clic, le fil d’Ariane permet de remonter.
- [ ] Performances : la liste se met à jour toutes les 2 secondes ; « Quitter » ferme proprement une app (le Bloc-notes, par exemple).
- [ ] Sécurité : les protections correspondent à Sécurité Windows ; « Activer… » ouvre le bon réglage.
- [ ] Sécurité : « Analyse rapide » lance Microsoft Defender, « Arrêter » l’interrompt.
- [ ] Programmes au démarrage : rien d’alarmant sur un PC sain (au plus des « à surveiller » que tu reconnais).
