// NOVA Browser — préchargement des onglets (fichier généré par tools/sync-shared.mjs, ne pas modifier tab.js).
'use strict';
const { contextBridge, ipcRenderer } = require('electron');
let cfg = {};
try { cfg = ipcRenderer.sendSync('nova:preload-config', location.href) || {}; } catch (e) {}

if (cfg.internal) {
  // Pages internes nova:// uniquement : accès au pont NOVA.
  contextBridge.exposeInMainWorld('__novaNative', {
    invoke: (m, a) => ipcRenderer.invoke('nova:invoke', m, a),
    onEvent: (cb) => ipcRenderer.on('nova:event', (_e, name, data) => cb(name, data))
  });
} else if (cfg.inject) {
  // Le détail d'un événement ne traverse pas l'isolation de contexte : le type d'événement porte l'information.
  for (const k of ['youtube', 'popups']) document.addEventListener('__nova_report_' + k, () => ipcRenderer.send('nova:report', k, 1));
  try {
    contextBridge.executeInMainWorld({ func: novaMainWorld, args: [cfg] });
  } catch (e) { console.warn('NOVA: injection impossible', e); }
}

function novaMainWorld(cfg) {
  const report = (k) => { try { document.dispatchEvent(new Event('__nova_report_' + k)); } catch (e) {} };
  if (cfg.gpc) {
    try { Object.defineProperty(Navigator.prototype, 'globalPrivacyControl', { get: () => true, configurable: true }); } catch (e) {}
  }
  if (cfg.popups) {
    const open = window.open;
    window.open = function () {
      const ua = navigator.userActivation;
      if (ua && !ua.isActive) { report('popups', 1); return null; }
      return open.apply(this, arguments);
    };
  }
  if (cfg.yt) {
    window.__NOVA_YT_RULES__ = cfg.yt;
    window.__novaReport = report;
    /*__NOVA_YOUTUBE__*/
  }
}
