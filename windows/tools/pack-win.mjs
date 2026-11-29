// Empaquette NOVA Browser pour Windows x64 (application portable, sans installation).
import { packager } from '@electron/packager';
import path from 'node:path';
const root = path.join(path.dirname(new URL(import.meta.url).pathname), '..');
const out = await packager({
  dir: root,
  out: path.join(root, '..', 'dist'),
  overwrite: true,
  platform: 'win32',
  arch: 'x64',
  name: 'NOVA Browser',
  executableName: 'NOVA Browser',
  appVersion: '1.0.0',
  buildVersion: '1.0.0',
  appCopyright: 'NOVA Browser',
  icon: path.join(root, 'shared', 'nova.ico'),
  asar: { unpack: '**/node_modules/@ghostery/adblocker-electron-preload/**' },
  prune: true,
  ignore: [/^\/tools(\/|$)/, /^\/dist(\/|$)/, /tab\.template\.js$/, /\.map$/],
  win32metadata: { CompanyName: 'NOVA', FileDescription: 'NOVA Browser', ProductName: 'NOVA Browser', InternalName: 'NOVA Browser', OriginalFilename: 'NOVA Browser.exe' }
});
console.log(out);
