#!/usr/bin/env node
// NOVA Browser — compilateur de listes de filtrage.
// Transforme les listes ABP (EasyList, EasyPrivacy, Liste FR, Peter Lowe) et les listes
// d'hôtes malveillants (URLhaus, Phishing) en un format compact « nova-filters.json »
// utilisé par les versions macOS et Android (la version Windows/Electron utilise en plus
// le moteur Ghostery qui comprend la syntaxe complète).
//
// Les mêmes règles de parsing sont réimplémentées dans macos/Sources/FilterCompiler.swift
// et android/.../FilterCompiler.kt pour les mises à jour sur l'appareil. Toute
// modification ici doit y être reportée.
import fs from 'node:fs';
import path from 'node:path';

const here = path.dirname(new URL(import.meta.url).pathname);
const rawDir = path.join(here, '..', 'filters', 'raw');
const outFile = path.join(here, '..', 'filters', 'nova-filters.json');

const ALLOWED_OPTS = new Set(['third-party', '3p', 'script', 'image', 'stylesheet', 'subdocument',
  'xmlhttprequest', 'media', 'object', 'other', 'ping', 'font', 'popup', 'websocket', 'all', 'important']);
const BAD_SELECTOR = /:-abp-|:has-text|:xpath|:matches-|:upward|:remove|:style|:min-text|:watch-attr|:contains|\+js|:matches-css|:others/;
const HOST_RE = /^[a-z0-9][a-z0-9.-]*\.[a-z0-9-]{2,}$/;

export function parseAbp(text, cat, acc) {
  for (let line of text.split(/\r?\n/)) {
    line = line.trim();
    if (!line || line[0] === '!' || line[0] === '[') continue;
    if (line.includes('#@#') || line.includes('#?#') || line.includes('#$#') || line.includes('#%#')) continue;
    const hh = line.indexOf('##');
    if (hh >= 0) {
      const doms = line.slice(0, hh);
      const sel = line.slice(hh + 2);
      if (!sel || BAD_SELECTOR.test(sel) || sel.startsWith('+')) continue;
      if (!doms) { acc.cssGeneric.add(sel); continue; }
      for (const d of doms.split(',')) {
        if (!d || d.startsWith('~') || d.includes('*') || d.includes('/')) continue;
        (acc.cssSites[d] ||= new Set()).add(sel);
      }
      continue;
    }
    let exception = false;
    if (line.startsWith('@@')) { exception = true; line = line.slice(2); }
    if (!line.startsWith('||')) continue;
    const dollar = line.indexOf('$');
    const pattern = dollar >= 0 ? line.slice(2, dollar) : line.slice(2);
    const opts = dollar >= 0 ? line.slice(dollar + 1).split(',') : [];
    if (!pattern.endsWith('^')) continue;
    const host = pattern.slice(0, -1).toLowerCase();
    if (!HOST_RE.test(host)) continue;
    let thirdParty = false, ok = true;
    for (const o of opts) {
      if (o === 'third-party' || o === '3p') thirdParty = true;
      else if (!ALLOWED_OPTS.has(o)) { ok = false; break; }
    }
    if (!ok) continue;
    if (exception) { if (opts.length === 0 || opts.every(o => ALLOWED_OPTS.has(o))) acc.allow.add(host); continue; }
    (thirdParty ? acc[cat + '3p'] : acc[cat]).add(host);
  }
}

export function parseHosts(text, set) {
  for (let line of text.split(/\r?\n/)) {
    line = line.trim();
    if (!line || line[0] === '#') continue;
    const parts = line.split(/\s+/);
    const h = (parts.length > 1 ? parts[1] : parts[0]).toLowerCase();
    if (HOST_RE.test(h)) set.add(h);
  }
}

function main() {
  const acc = { ads: new Set(), ads3p: new Set(), trackers: new Set(), trackers3p: new Set(),
    allow: new Set(), malware: new Set(), cssGeneric: new Set(), cssSites: {} };
  const read = f => fs.readFileSync(path.join(rawDir, f), 'utf8');
  parseAbp(read('easylist.txt'), 'ads', acc);
  parseAbp(read('liste_fr.txt'), 'ads', acc);
  parseAbp(read('serverlist.php'), 'ads', acc);
  parseAbp(read('easyprivacy.txt'), 'trackers', acc);
  parseHosts(read('urlhaus-filter-hosts.txt'), acc.malware);
  parseHosts(read('phishing-filter-hosts.txt'), acc.malware);
  // Un domaine déjà bloqué sans condition n'a pas besoin de l'être en « tiers seulement ».
  for (const c of ['ads', 'trackers']) for (const h of acc[c]) acc[c + '3p'].delete(h);
  const out = {
    format: 1,
    generated: new Date().toISOString(),
    sources: ['EasyList', 'EasyPrivacy', 'Liste FR', "Peter Lowe's list", 'URLhaus (malware-filter)', 'Phishing (malware-filter)'],
  };
  for (const k of ['ads', 'ads3p', 'trackers', 'trackers3p', 'allow', 'malware', 'cssGeneric']) out[k] = [...acc[k]].sort();
  out.cssSites = Object.fromEntries(Object.entries(acc.cssSites).map(([d, s]) => [d, [...s]]));
  fs.writeFileSync(outFile, JSON.stringify(out));
  const stats = Object.fromEntries(Object.entries(out).filter(([, v]) => Array.isArray(v)).map(([k, v]) => [k, v.length]));
  stats.cssSites = Object.keys(out.cssSites).length;
  console.log(JSON.stringify(stats), (fs.statSync(outFile).size / 1e6).toFixed(1) + ' Mo');
}

if (process.argv[1] && path.resolve(process.argv[1]) === path.resolve(new URL(import.meta.url).pathname)) main();
