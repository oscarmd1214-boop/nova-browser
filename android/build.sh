#!/bin/bash
# Copie les ressources partagées dans l'APK puis compile (debug pour tests, release signée).
set -euo pipefail
cd "$(dirname "$0")"
A=app/src/main/assets/shared
rm -rf "$A"; mkdir -p "$A/filters"
cp -R ../shared/pages ../shared/i18n ../shared/scripts "$A/"
cp ../shared/filters/nova-filters.json ../shared/filters/youtube.json "$A/filters/"
export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
./gradlew --console=plain "${@:-assembleRelease}"
