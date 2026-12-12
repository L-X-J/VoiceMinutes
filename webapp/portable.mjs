import { readFileSync, writeFileSync } from 'node:fs'
const read = (file) => readFileSync('dist/' + file, 'utf8')
const uri = (name, mime) => 'data:' + mime + ';base64,' + readFileSync('dist/' + name).toString('base64')
const audio = Object.fromEntries(
  Array.from({ length: 5 }, (_, i) => ['demo' + i, uri('demo' + i + '.mp3', 'audio/mpeg')]),
)
const icon = uri('icon.svg', 'image/svg+xml')
const page = read('index.html')
  .replace(
    /<script [^>]*src="([^"]+)"[^>]*><\/script>/,
    (_, file) =>
      '<script type="module">window.vmAudio=' +
      JSON.stringify(audio) +
      ';\n' +
      read(file)
        .replaceAll('./icon.svg', icon)
        .replace(/<\/script/gi, '<\\/script') +
      '\n</script>',
  )
  .replace(
    /<link rel="stylesheet"[^>]*href="([^"]+)"[^>]*>/,
    (_, file) =>
      '<style>' +
      read(file).replace(/\/assets\/landscape-[\w-]+\.svg/g, (src) => uri(src, 'image/svg+xml')) +
      '</style>',
  )
  .replace('./icon.svg', icon)
writeFileSync('dist/VoiceMinutes.html', page)
