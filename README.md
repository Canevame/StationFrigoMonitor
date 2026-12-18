# StationFrigo Monitor

Application Flutter Android de surveillance Domoticz.

## Configuration incluse
- Serveur par défaut : `http://10.3.141.1:9090`
- IDX : 15, 16 et 17
- Rafraîchissement : 10 secondes
- Seuils et activation d'alertes configurables individuellement
- Graphique d'historique (si l'API Domoticz renvoie les données attendues)
- Notifications locales Android

## Compiler sans Android Studio
1. Installer Flutter SDK et Visual Studio Code (ou utiliser GitHub).
2. Créer un dépôt GitHub et y envoyer le contenu de ce dossier.
3. Ouvrir l'onglet **Actions** du dépôt.
4. Lancer **Build StationFrigo APK** avec **Run workflow**.
5. Télécharger l'artefact `StationFrigoMonitor-APK` lorsque le workflow est terminé.
6. Extraire `app-release.apk` et l'installer sur le téléphone.

## Important : API et réseau
Le téléphone doit être connecté au même réseau que Domoticz, ou disposer d'un VPN donnant accès à `10.3.141.1`.
L'application utilise HTTP en clair pour l'adresse locale fournie. Ne publiez pas ce serveur sur Internet sans HTTPS et authentification.
Les notifications sont évaluées lors des actualisations lorsque l'application est ouverte. Android peut suspendre l'actualisation en arrière-plan.

L'API standard des appareils est `json.htm?type=devices&rid=IDX`. L'historique tente `json.htm?type=graph&sensor=counter&idx=IDX&range=day`. Selon la version et le type exact de matériel Domoticz, la structure de l'historique peut demander un ajustement.
