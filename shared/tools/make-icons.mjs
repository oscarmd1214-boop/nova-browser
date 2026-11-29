import { Resvg } from '@resvg/resvg-js';
import fs from 'node:fs'; import path from 'node:path';
const here = path.dirname(new URL(import.meta.url).pathname);
const brand = path.join(here, '..', 'brand');
const svg = fs.readFileSync(path.join(brand, 'logo.svg'), 'utf8');
const render = (size, src = svg) => new Resvg(src, { fitTo: { mode: 'width', value: size } }).render().asPng();
const out = path.join(brand, 'png'); fs.mkdirSync(out, { recursive: true });
for (const s of [16, 32, 48, 64, 128, 256, 512, 1024]) fs.writeFileSync(path.join(out, `nova-${s}.png`), render(s));
// ICO (PNG embarqués) pour Windows
const sizes = [16, 32, 48, 64, 128, 256];
const imgs = sizes.map(s => render(s));
const header = Buffer.alloc(6); header.writeUInt16LE(0, 0); header.writeUInt16LE(1, 2); header.writeUInt16LE(sizes.length, 4);
let offset = 6 + 16 * sizes.length; const dir = [];
sizes.forEach((s, i) => { const e = Buffer.alloc(16); e.writeUInt8(s >= 256 ? 0 : s, 0); e.writeUInt8(s >= 256 ? 0 : s, 1);
  e.writeUInt16LE(1, 4); e.writeUInt16LE(32, 6); e.writeUInt32LE(imgs[i].length, 8); e.writeUInt32LE(offset, 12); offset += imgs[i].length; dir.push(e); });
fs.writeFileSync(path.join(brand, 'nova.ico'), Buffer.concat([header, ...dir, ...imgs]));
// iconset macOS
const iset = path.join(brand, 'nova.iconset'); fs.mkdirSync(iset, { recursive: true });
for (const s of [16, 32, 128, 256, 512]) { fs.writeFileSync(path.join(iset, `icon_${s}x${s}.png`), render(s)); fs.writeFileSync(path.join(iset, `icon_${s}x${s}@2x.png`), render(s * 2)); }
// Android : icône pleine (legacy) + premier plan adaptatif (sans fond, zone sûre 66 %)
const fg = svg.replace(/<rect[^>]*\/>/, '').replace('viewBox="0 0 1024 1024"', 'viewBox="-256 -256 1536 1536"');
const andr = path.join(brand, 'android'); fs.mkdirSync(andr, { recursive: true });
for (const [d, s] of Object.entries({ mdpi: 48, hdpi: 72, xhdpi: 96, xxhdpi: 144, xxxhdpi: 192 })) {
  fs.mkdirSync(path.join(andr, `mipmap-${d}`), { recursive: true });
  fs.writeFileSync(path.join(andr, `mipmap-${d}`, 'ic_launcher.png'), render(s));
  fs.writeFileSync(path.join(andr, `mipmap-${d}`, 'ic_launcher_foreground.png'), render(Math.round(s * 2.25), fg));
}
console.log('icônes générées');
