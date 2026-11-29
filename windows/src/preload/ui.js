// NOVA Browser — préchargement de l'interface (barre d'outils, assistant).
'use strict';
const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('__novaNative', {
  invoke: (m, a) => ipcRenderer.invoke('nova:invoke', m, a),
  onEvent: (cb) => ipcRenderer.on('nova:event', (_e, name, data) => cb(name, data))
});
