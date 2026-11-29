'use strict';
// Stockage local JSON (écritures atomiques, différées). Aucune donnée ne quitte l'appareil.
const fs = require('fs');
const path = require('path');

class JsonStore {
  constructor(dir, name, defaults) {
    this.file = path.join(dir, name + '.json');
    this.defaults = defaults;
    this.timer = null;
    try { this.data = JSON.parse(fs.readFileSync(this.file, 'utf8')); }
    catch (e) { this.data = typeof defaults === 'function' ? defaults() : JSON.parse(JSON.stringify(defaults)); }
    if (this.data && typeof this.data === 'object' && !Array.isArray(this.data) && defaults && !Array.isArray(defaults) && typeof defaults === 'object') {
      this.data = Object.assign({}, defaults, this.data);
    }
  }
  save() { clearTimeout(this.timer); this.timer = setTimeout(() => this.saveNow(), 300); }
  saveNow() {
    clearTimeout(this.timer); this.timer = null;
    try {
      const tmp = this.file + '.tmp';
      fs.writeFileSync(tmp, JSON.stringify(this.data));
      fs.renameSync(tmp, this.file);
    } catch (e) { console.error('[store]', this.file, e.message); }
  }
  flush() { if (this.timer) this.saveNow(); }
}

const DEFAULT_SETTINGS = {
  setupDone: false, language: 'fr', theme: 'auto', searchEngine: 'google',
  adblock: true, trackers: true, popups: true, safeBrowsing: true, youtube: true,
  cookies: 'block-third-party', doNotTrack: true, clearOnExit: false,
  showClock: true, background: 'aurora', customBackground: '', restoreTabs: true
};
const DEFAULT_BOOKMARKS = [
  { id: 1, title: 'YouTube', url: 'https://www.youtube.com/' },
  { id: 2, title: 'Wikipédia', url: 'https://fr.wikipedia.org/' },
  { id: 3, title: 'Google Maps', url: 'https://maps.google.com/' },
  { id: 4, title: 'Gmail', url: 'https://mail.google.com/' },
  { id: 5, title: 'Le Monde', url: 'https://www.lemonde.fr/' },
  { id: 6, title: 'Météo-France', url: 'https://meteofrance.com/' }
];

module.exports = { JsonStore, DEFAULT_SETTINGS, DEFAULT_BOOKMARKS };
