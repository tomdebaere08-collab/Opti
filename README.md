# ZeroLag : optimiseur Fortnite pour PC

ZeroLag est une petite appli Windows 10/11 avec interface graphique. Elle optimise le **réseau**, la **latence système**, la **souris** et le **clavier** pour Fortnite. Elle ne demande aucune installation : c'est un script PowerShell lisible, et chaque modification peut être annulée.

> Outil indépendant, non affilié à Epic Games. Il ne touche à aucun fichier du jeu, sauf la limite de FPS dans `GameUserSettings.ini`, et seulement si tu cliques sur le bouton prévu pour ça.

## Lancer

1. Télécharge le dossier `fortnite-optimizer` (ou le ZIP du dépôt), puis extrais-le.
2. Double-clique sur **`Lancer-ZeroLag.bat`** et accepte la demande administrateur.
3. Va dans **Tableau de bord**, puis clique sur **Tester mon ping Fortnite** et **Optimiser maintenant**.
4. Redémarre le PC.

Si Windows bloque le fichier, fais clic droit, **Propriétés**, coche **Débloquer**, puis OK.

## Ce que fait chaque onglet

| Onglet | Contenu |
|---|---|
| **Tableau de bord** | Infos du PC et de la connexion (avec une alerte si tu es en Wi-Fi). Test de ping, gigue et perte de paquets vers ta box et les 8 régions Fortnite, avec la meilleure région conseillée. Optimisation en 1 clic, avec un point de restauration créé avant. |
| **Réseau** | Bridage réseau multimédia retiré, Nagle désactivé, priorité QoS DSCP 46 pour Fortnite, paramètres TCP sains, carte réseau jamais en veille. En option : Ethernet économique (EEE) désactivé et DNS Cloudflare. |
| **Système et latence** | Plan Performances ultimes, Mode Jeu, enregistrement Game DVR désactivé, priorité MMCSS « Games », HAGS en option, nettoyage des fichiers temporaires et des logs. Le cache des shaders est gardé. |
| **Souris et clavier** | Accélération souris coupée, pointeur à 6/11, répétition clavier au plus rapide, popups des touches rémanentes bloqués, ports USB jamais en veille. Calculateur eDPI et cm/360. Section **SteelSeries Apex Pro Mini** : détection du clavier, ouverture de SteelSeries GG et réglages conseillés (actionnement, Rapid Trigger, mode jeu). |
| **Fortnite** | **Presets graphiques écrits dans la config du jeu** : Compétitif (mode Performance, FPS max), Équilibré (DirectX 12) ou juste la limite FPS. V-Sync, flou de mouvement et accélération souris coupés. La limite FPS se cale sur la fréquence de ton écran. S'y ajoutent la priorité CPU haute, le GPU haute performance et, en option, la désactivation des optimisations plein écran. |
| **Restauration** | Remet **tout** comme avant : registre, plan d'alimentation, DNS, QoS, carte réseau et config Fortnite. Crée aussi un point de restauration Windows. |

Les valeurs d'origine sont sauvegardées dans `%LOCALAPPDATA%\ZeroLag\sauvegarde.json`.

## Ce qu'aucun logiciel ne peut faire

Le ping dépend surtout de la **distance jusqu'au serveur** et de la **qualité de ta ligne**. ZeroLag enlève les freins côté Windows, comme les bridages, les mises en veille et les priorités. Il ne peut pas rapprocher le serveur. Voici les gains les plus importants, par ordre :

1. **Câble Ethernet** au lieu du Wi-Fi.
2. La bonne **région de matchmaking** : celle que le test de ping recommande.
3. Personne qui télécharge ou regarde du streaming sur la même box pendant que tu joues.
4. Dans le jeu : NVIDIA Reflex **Activé + Boost**, V-Sync **désactivé**, mode Performance ou DirectX 12, plein écran.
