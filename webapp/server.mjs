import { createServer } from 'node:http'
import { createReadStream, statSync } from 'node:fs'
import { pathToFileURL } from 'node:url'
import { extname } from 'node:path'

import { handle } from './api.mjs'
export function server(port) {
  return createServer(async (req, res) => {
    const origin = 'http://' + req.headers.host
    const path = req.url.split('?')[0]
    res.setHeader(
      'Content-Security-Policy',
      "default-src 'self'; style-src 'self' 'unsafe-inline'; media-src 'self' blob:; object-src 'none'; base-uri 'none'; frame-ancestors 'none'",
    )
    res.setHeader('X-Content-Type-Options', 'nosniff')
    res.setHeader('Cache-Control', 'no-store')
    if (!['127.0.0.1:' + port, 'localhost:' + port].includes(req.headers.host))
      return res.writeHead(403).end()
    if (path.startsWith('/api/')) {
      try {
        const request = new Request(origin + req.url, {
          method: req.method,
          headers: req.headers,
          ...(req.method === 'POST' && { body: req, duplex: 'half' }),
        })
        const result = await handle(request)
        res.writeHead(result.status, Object.fromEntries(result.headers))
        res.end(new Uint8Array(await result.arrayBuffer()))
      } catch {
        res.writeHead(400).end()
      }
      return
    }
    if (!['GET', 'HEAD'].includes(req.method) || !/^\/(assets\/)?[\w.-]*$/.test(path))
      return res.writeHead(404).end()
    const file = new URL('./dist' + (path === '/' ? '/index.html' : path), import.meta.url)
    const type = {
      '.html': 'text/html; charset=utf-8',
      '.css': 'text/css',
      '.js': 'text/javascript',
      '.svg': 'image/svg+xml',
      '.mp3': 'audio/mpeg',
      '.txt': 'text/plain; charset=utf-8',
    }[extname(file.pathname)]
    if (!type || !statSync(file, { throwIfNoEntry: false })?.isFile()) return res.writeHead(404).end()
    res.setHeader('Content-Type', type)
    res.setHeader('Content-Length', statSync(file).size)
    createReadStream(file).pipe(res)
  })
}
if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  const port = Number(process.env.PORT || 4173)
  server(port).listen(port, '127.0.0.1', () => console.log('声笺 http://127.0.0.1:' + port))
}
