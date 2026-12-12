import { copyFile, readFile, writeFile } from 'node:fs/promises'
const lame = 'node_modules/@breezystack/lamejs/'
await copyFile(lame + 'dist/lamejs.js', 'dist/lamejs.js')
let notices =
  'MP3 encoding uses LAME (https://lame.sourceforge.net/) and the unmodified, replaceable module @breezystack/lamejs 1.2.7 (LGPL-3.0). Source: https://github.com/shijinyu/lamejs\n'
for (const path of [
  lame + 'LICENSE',
  'licenses/LGPL-3.txt',
  'licenses/GPL-3.txt',
  'node_modules/idb/LICENSE',
  'node_modules/lucide-react/LICENSE',
  'node_modules/react/LICENSE',
  'node_modules/react-dom/LICENSE',
  'node_modules/scheduler/LICENSE',
]) {
  notices += '\n' + path + '\n' + (await readFile(path, 'utf8'))
}
await writeFile('dist/licenses.txt', notices)
