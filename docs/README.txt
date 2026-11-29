NOVA BROWSER 1.0.0
==================

Navigateur Internet personnel : interface inspirée de Safari, bloqueur de publicités intégré,
assistant de première configuration « NOVA Setup », français par défaut (anglais disponible).

CONTENU DU DOSSIER
  Windows/NOVA Browser.exe   Application portable Windows 10/11 64 bits (x64). Ce n'est PAS un
                             installateur : double-cliquer lance directement le navigateur.
                             Les autres fichiers du dossier Windows (DLL, resources, locales…) sont
                             nécessaires : ne pas les séparer de l'exe.
  macOS/NOVA Browser.app     Application macOS 13 ou plus récent, universelle (Apple Silicon + Intel).
  Android/NOVA Browser.apk   Application Android 8.0 à 16 (cible Android 16), téléphone et tablette.
  iOS/                       Sources iOS uniquement (pas d'IPA : voir iOS/LISEZMOI.txt).
  Documentation/             Ce fichier et le guide d'installation.

FONCTIONNALITÉS
  • NOVA Setup au premier lancement (7 écrans animés) : bienvenue, langue, apparence avec aperçu en
    direct, moteur de recherche (Google, Bing, DuckDuckGo, Ecosia), protection, confidentialité, fin.
    Relançable depuis Réglages > « Recommencer la configuration NOVA Setup ».
  • Barre d'adresse intelligente (adresse ou recherche, suggestions depuis favoris et historique).
  • Onglets multiples, vue d'ensemble des onglets, restauration des onglets au redémarrage,
    navigation privée (données effacées à la fermeture des onglets privés).
  • Favoris, historique, téléchargements, recherche dans la page, zoom, impression (ordinateur).
  • Page « Nouvel onglet » : logo, recherche, favoris, sites récents, heure et date (désactivables),
    fond d'écran personnalisable (6 fonds ou image personnelle).
  • Thème clair, sombre ou automatique.
  • Bloqueur intégré (sans extension) :
      - Listes reconnues : EasyList, EasyPrivacy, Liste FR, liste de Peter Lowe (+ filtres uBlock
        Origin sur Windows), sites dangereux URLhaus et Phishing Filter.
      - Publicités, traqueurs, scripts publicitaires, fenêtres surgissantes, sites dangereux.
      - Compteurs (publicités, traqueurs, YouTube, pop-ups), bouclier par site, liste de sites autorisés.
      - Mise à jour des listes : Réglages > Listes de filtrage > « Mettre à jour maintenant ».
  • YouTube : filtrage des domaines et ressources publicitaires connus, retrait des blocs
    publicitaires des réponses du lecteur, masquage des emplacements, passage automatique d'une
    publicité qui s'afficherait malgré tout. Règles dans un fichier séparé (youtube.json) pour
    pouvoir les faire évoluer. EFFICACITÉ NON GARANTIE : YouTube modifie régulièrement son
    fonctionnement. Aucune vidéo n'est téléchargée, aucune restriction d'accès n'est contournée.
  • Confidentialité : cookies tiers bloqués par défaut, signal Global Privacy Control / Do Not
    Track, effacement automatique des données à la fermeture (option).
  • Aucune donnée n'est envoyée à un serveur NOVA (il n'en existe pas). Aucun mot de passe n'est
    enregistré par NOVA.

MOTEURS
  Windows : Chromium (Electron 45, Chromium 156), embarqué : WebView2 n'est pas nécessaire.
  macOS   : WebKit (WKWebView, le moteur de Safari) + listes de règles natives WebKit.
  Android : Android System WebView (Chromium), mis à jour par le Play Store.

DONNÉES
  Windows : dossier « NOVA Data » à côté de NOVA Browser.exe (donc sur le disque externe).
            Si le disque est en lecture seule : %APPDATA%\NOVA Browser.
            Le cache temporaire va dans le dossier temporaire de Windows.
  macOS   : ~/Library/Application Support/NOVA Browser
  Android : stockage privé de l'application.
