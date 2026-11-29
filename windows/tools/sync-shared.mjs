// Copie les ressources partagées (../shared) dans l'application et génère le préchargement des onglets.
import fs from 'node:fs';
import path from 'node:path';
const root = path.join(path.dirname(new URL(import.meta.url).pathname), '..');
const shared = path.join(root, '..', 'shared');
const dest = path.join(root, 'shared');
fs.rmSync(dest, { recursive: true, force: true });
for (const d of ['pages', 'i18n', 'brand/png']) fs.cpSync(path.join(shared, d), path.join(dest, d), { recursive: true });
fs.mkdirSync(path.join(dest, 'filters'), { recursive: true });
for (const f of ['nova-filters.json', 'youtube.json']) fs.copyFileSync(path.join(shared, 'filters', f), path.join(dest, 'filters', f));
fs.copyFileSync(path.join(shared, 'brand', 'nova.ico'), path.join(dest, 'nova.ico'));
fs.copyFileSync(path.join(shared, 'brand', 'nova.icns'), path.join(dest, 'nova.icns'));
const yt = fs.readFileSync(path.join(shared, 'scripts', 'youtube.js'), 'utf8');
const tpl = fs.readFileSync(path.join(root, 'src', 'preload', 'tab.template.js'), 'utf8');
fs.writeFileSync(path.join(root, 'src', 'preload', 'tab.js'), tpl.replace('/*__NOVA_YOUTUBE__*/', yt));
console.log('ressources partagées synchronisées');
