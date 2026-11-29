# NOVA Browser

Navigateur Internet personnel multiplateforme : interface inspirée de Safari, bloqueur de publicités intégré,
assistant de première configuration **NOVA Setup**, français par défaut.

| Plateforme | Technologie | Livrable |
|---|---|---|
| Windows 10/11 x64 | Electron 45 (Chromium 156) + moteur de filtrage Ghostery | `NOVA Browser.exe` portable (dossier complet) |
| macOS 13+ (Apple Silicon + Intel) | Swift / AppKit / WKWebView + WKContentRuleList | `NOVA Browser.app` universelle |
| Android 8 → 16 | Kotlin / Android System WebView | `NOVA Browser.apk` |
| iOS / iPadOS 16+ | Swift / UIKit / WKWebView | sources uniquement (nécessite Xcode) |

Les binaires sont dans les **Releases** du dépôt.

## Arborescence
- `shared/` : pages internes communes (assistant, nouvel onglet, réglages, bibliothèque, avertissement), traductions, logo, listes de filtrage compilées, règles et script YouTube, outils.
- `windows/` : application Electron (`npm i`, `node tools/sync-shared.mjs`, `npm start`, `node tools/pack-win.mjs`).
- `macos/` : `./build.sh` (swiftc, sans Xcode) → `dist/macos/NOVA Browser.app`.
- `android/` : `./build.sh assembleRelease` (clé de signature à fournir dans `android/signing/`, non versionnée).
- `ios/` : `xcodegen generate` puis Xcode.
- `docs/` : README et guide d'installation en français.

## Notes
- Le blocage des publicités YouTube n'est pas garanti : YouTube change souvent son fonctionnement.
- Aucune donnée n'est envoyée à un serveur NOVA.
