import { spawn } from 'node:child_process'
import { setTimeout as sleep } from 'node:timers/promises'
import { inspectBuild, verify } from './pages-deploy.mjs'

const expected = await inspectBuild()
const port = '8788'
const origin = 'http://127.0.0.1:' + port
const server = spawn('./node_modules/.bin/wrangler', [
  'pages', 'dev', 'build/web', '--ip', '127.0.0.1', '--port', port,
], { stdio: 'inherit', detached: true, env: { ...process.env, WRANGLER_SEND_METRICS: 'false' } })
try {
  for (let i = 0; ; i++) {
    if (server.exitCode != null || i >= 80) throw Error('Wrangler failed to start')
    if (await fetch(origin, {signal: AbortSignal.timeout(1500)}).catch(() => false)) break
    await sleep(250)
  }
  await verify(origin, expected)
  console.log('Pages local verification passed: ' + expected.commit)
} finally {
  if (server.pid && server.exitCode == null) process.kill(-server.pid, 'SIGTERM')
}
