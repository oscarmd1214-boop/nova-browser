// Construit le moteur Ghostery sérialisé embarqué (assets/engine.bin) à partir des listes
// maintenues (EasyList, EasyPrivacy, Peter Lowe, uBlock Origin, Liste FR).
import fs from 'node:fs';
import path from 'node:path';
import { ElectronBlocker, adsAndTrackingLists, fetchLists, fetchResources } from '@ghostery/adblocker-electron';
const here = path.dirname(new URL(import.meta.url).pathname);
const urls = [...adsAndTrackingLists, 'https://easylist-downloads.adblockplus.org/liste_fr.txt'];
const lists = await fetchLists(fetch, urls);
const resources = await fetchResources(fetch);
const engine = ElectronBlocker.parse(lists.join('\n'), { enableCompression: true, loadCosmeticFilters: true, loadNetworkFilters: true, enableHtmlFiltering: false });
engine.updateResources(resources, '' + resources.length);
const buf = engine.serialize();
fs.writeFileSync(path.join(here, '..', 'assets', 'engine.bin'), buf);
const f = engine.getFilters();
fs.writeFileSync(path.join(here, '..', 'assets', 'engine.json'), JSON.stringify({ generated: new Date().toISOString(), lists: urls.length,
  rules: f.networkFilters.length + f.cosmeticFilters.length }));
console.log('engine.bin', (buf.length / 1e6).toFixed(2), 'Mo,', urls.length, 'listes');
