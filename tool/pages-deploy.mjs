import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { readFile, writeFile, readdir, stat } from 'node:fs/promises'
import { setTimeout as sleep } from 'node:timers/promises'
import { pathToFileURL } from 'node:url'

const project = 'voiceminutes',
  branch = 'main',
  zoneName = 'icxl.net'
export const hostname = project + '.' + zoneName
const api = 'https://api.cloudflare.com/client/v4/'
function check(ok, message) {
  if (!ok) throw Error(message)
}

async function cloudflare(path, body) {
  const res = await fetch(api + path, {
    method: body ? 'POST' : 'GET',
    headers: {
      Authorization: 'Bearer ' + process.env.CLOUDFLARE_API_TOKEN,
      'Content-Type': 'application/json',
    },
    body: body ? JSON.stringify(body) : undefined,
    redirect: 'error',
    signal: AbortSignal.timeout(30000),
  })
  const json = await res.json()
  if (
    !body &&
    res.status === 404 &&
    path.endsWith('/pages/projects/' + project) &&
    json.errors?.some((e) => e.code === 8000007)
  )
    return null
  const scope = path.includes('/dns_records')
    ? body
      ? 'DNS record creation for icxl.net (Zone > DNS > Edit)'
      : 'DNS record lookup for icxl.net (GET dns_records). Check Zone > DNS, zone scope and the Actions token'
    : path.includes('/pages/')
      ? 'Cloudflare Pages Edit'
      : path.startsWith('zones')
        ? 'Zone Read'
        : 'Account Read or CLOUDFLARE_ACCOUNT_ID'
  check(
    res.ok && json.success,
    'Cloudflare HTTP ' +
      res.status +
      ' (' +
      (json.errors?.[0]?.code ?? 'unknown') +
      '). Check ' +
      scope +
      '.',
  )
  return json.result
}

// Stop at the first *planned* write. All read failures and hostname
// conflicts must still fail the preflight, including on a brand new site.
export async function preflight(read, setup, accountId) {
  const needsSetup = new Error('Setup required')
  try {
    await prepare((path, body) => {
      if (body) throw needsSetup
      return read(path)
    }, setup, accountId)
    return 'Pages project and custom domain readable. Write permissions have not been tested.'
  } catch (error) {
    if (error !== needsSetup) throw error
    return 'Read checks passed. Initial setup required. No resources modified or write permissions tested.'
  }
}

export async function prepare(cf, setup, accountId) {
  let zone
  if (setup) {
    const zones = await cf('zones?name=' + zoneName)
    check(
      zones.length === 1 && zones[0].name === zoneName && zones[0].status === 'active',
      'Expected one active icxl.net zone',
    )
    zone = zones[0]
    check(!accountId || zone.account.id === accountId, 'Unexpected account for icxl.net')
    accountId = zone.account.id
  }
  if (!accountId) {
    const accounts = await cf('accounts?per_page=2')
    check(accounts.length === 1, 'Set CLOUDFLARE_ACCOUNT_ID to select the Pages account')
    accountId = accounts[0].id
  }
  check(/^[a-f0-9]{32}$/.test(accountId), 'Invalid Cloudflare account ID')
  const base = 'accounts/' + accountId + '/pages/projects'
  const path = base + '/' + project
  let site = await cf(path)
  // Only create a missing project when the name is available and setup was requested.
  if (!site) {
    check(setup, 'Create the Pages project with --setup first')
    const existing = await cf('zones/' + zone.id + '/dns_records?name=' + hostname)
    check(!existing.length, 'Domain already in use. No DNS changes made.')
    site = await cf(base, { name: project, production_branch: branch })
  }
  check(
    site.name === project &&
      site.production_branch === branch &&
      !site.source?.type &&
      /^[a-z0-9-]+\.pages\.dev$/.test(site.subdomain),
    'Expected a direct-upload VoiceMinutes Pages project on main',
  )
  const domains = await cf(path + '/domains')
  const bound = domains.some((d) => d.name === hostname)
  if (!bound) {
    check(setup, 'Missing Pages custom domain. Run --setup first.')
    check(
      !domains.length && !site.canonical_deployment,
      'Refusing to take over an unrelated Pages project',
    )
  }
  const record = { type: 'CNAME', name: hostname, content: site.subdomain, proxied: true, ttl: 1 }
  async function hasRecord() {
    const existing = await cf('zones/' + zone.id + '/dns_records?name=' + hostname)
    if (!existing.length) return false
    check(
      existing.length === 1 &&
        existing[0].type === 'CNAME' &&
        existing[0].content === site.subdomain &&
        existing[0].proxied,
      'Domain already in use. No DNS changes made.',
    )
    return true
  }
  if (setup) {
    await hasRecord()
    if (!bound) await cf(path + '/domains', { name: hostname })
    if (!(await hasRecord())) await cf('zones/' + zone.id + '/dns_records', record)
    check(await hasRecord(), 'DNS record could not be verified')
  }
  return { accountId, subdomain: site.subdomain }
}

const output = 'build/web'
const required = [
  'demo/samples.json', ...Array.from({ length: 5 }, (_, i) => 'demo/demo' + i + '.mp3'),
  'assets/assets/fonts/NotoSansSC-Regular.ttf', 'assets/FontManifest.json',
  'index.html', 'flutter_bootstrap.js', 'main.dart.js', 'canvaskit/canvaskit.wasm',
  'vm_db.js', 'vm_files.js', 'vm_audio.js', 'vm_encode.js', 'vm_lame.js',
  'audio/capture.js', 'audio/decode.js', 'audio/mediabunny.min.js',
]
const digest = (data) => createHash('sha256').update(data).digest('hex')
const revision = () => execFileSync('git', ['rev-parse', 'HEAD'], { encoding: 'utf8' }).trim()

// Preserve Flutter's package_info_plus fields. Reject incomplete builds before
// touching any Cloudflare account, including the very first DNS setup.
export async function inspectBuild() {
  const sha = revision()
  const info = JSON.parse(await readFile(output + '/version.json', 'utf8'))
  const spec = await readFile('pubspec.yaml', 'utf8')
  check(spec.match(/^version:\s*(\S+)/m)?.[1] === info.version + '+' + info.build_number,
    'Flutter version differs from pubspec.yaml')
  const tag = process.env.GITHUB_REF_TYPE === 'tag' ? process.env.GITHUB_REF_NAME : null
  if (process.env.GITHUB_EVENT_NAME === 'release')
    check(tag === 'v' + info.version, 'Release tag differs from pubspec.yaml')
  const entries = await readdir(output, { recursive: true, withFileTypes: true })
  check(entries.length <= 20000, 'Too many Pages entries')
  for (const file of entries) {
    if (file.isDirectory()) continue
    check(file.isFile() && !/\.(pem|jks|p12|key|env|vmbackup|vmb|apk|aab)$/i.test(file.name),
      'Unexpected file in Pages output')
    const path = file.parentPath + '/' + file.name
    check((await stat(path)).size <= 25 * 1024 * 1024, 'Pages asset exceeds 25 MiB: ' + path)
  }
  const routes = JSON.parse(await readFile(output + '/_routes.json', 'utf8'))
  check(routes.version === 1 && routes.include.join() === '/api/*' && !routes.exclude.length,
    'Only API paths should invoke Pages Functions')
  const resources = {}
  for (const name of required) {
    const data = await readFile(output + '/' + name)
    check(data.length, 'Empty asset: ' + name)
    resources[name] = digest(data)
  }
  return {
    ...info, commit: sha, resources, tag,
  }
}

export async function verify(origin, expected, send = fetch) {
  const get = (path, options) =>
    send(origin + path, { redirect: 'error', signal: AbortSignal.timeout(30000), ...options })
  const version = await get('/version.json?revision=' + expected.commit)
  const deployed = version.ok && await version.json()
  check(deployed.commit === expected.commit && deployed.version === expected.version &&
    deployed.build_number === expected.build_number && deployed.tag === expected.tag,
    'Deployed revision does not match')
  // A 200 HTML fallback for a missing JS/wasm file must not pass this check.
  for (const [name, hash] of Object.entries(expected.resources)) {
    const asset = await get(name === 'index.html' ? '/' : '/' + name)
    check(asset.ok && digest(Buffer.from(await asset.arrayBuffer())) === hash,
      'Stale or missing asset: ' + name)
  }
  const deepLink = await get('/meeting/pages-check')
  check(deepLink.ok && (await deepLink.text()).includes('flutter_bootstrap.js'),
    'Missing Flutter SPA fallback')
  const probe = await get('/api/relay', { method: 'POST', headers: { Origin: origin }, body: '{}' })
  check(
    probe.status === 403 &&
      probe.headers.get('Cache-Control')?.includes('no-store') &&
      (await probe.json()).error,
    'Missing Pages Functions or authorization check',
  )
}

async function main() {
  if (process.argv.includes('--check-access')) {
    check(process.env.CLOUDFLARE_API_TOKEN, 'Missing CLOUDFLARE_API_TOKEN')
    console.log(await preflight(cloudflare, process.env.SETUP === 'true', process.env.CLOUDFLARE_ACCOUNT_ID))
    return
  }
  const expected = await inspectBuild()
  const sha = expected.commit
  check(!process.env.GITHUB_SHA || process.env.GITHUB_SHA === sha,
    'Checkout must correspond to the event commit')
  const stamp = JSON.stringify(expected) + '\n'
  if (process.argv.includes('--stamp')) {
    await writeFile(output + '/version.json', stamp)
    return
  }
  check((await readFile(output + '/version.json', 'utf8')) === stamp, 'Rebuild with npm run build:pages')
  check(!execFileSync('git', ['status', '--porcelain'], {encoding: 'utf8'}).trim(),
    'Deploy from a clean checkout only')
  check(
    process.env.CLOUDFLARE_API_TOKEN,
    'Missing CLOUDFLARE_API_TOKEN. Add it under GitHub Actions repository secrets.',
  )
  const { accountId, subdomain } = await prepare(
    cloudflare,
    process.argv.includes('--setup'),
    process.env.CLOUDFLARE_ACCOUNT_ID,
  )
  execFileSync(
    './node_modules/.bin/wrangler',
    ['pages', 'deploy', output, '--project-name', project, '--branch', branch, '--commit-hash', sha],
    {
      stdio: 'inherit',
      env: { ...process.env, CLOUDFLARE_ACCOUNT_ID: accountId, WRANGLER_SEND_METRICS: 'false' },
    },
  )
  for (const host of [subdomain, hostname]) {
    const origin = 'https://' + host
    for (let i = 0; ; i++) {
      try {
        await verify(origin, expected)
        console.log('Verified ' + origin + ' at ' + sha)
        break
      } catch (e) {
        if (i >= 29)
          throw Error('Check HTTPS, DNS and Pages activation for ' + host + ' (' + e.message + ')')
        await sleep(10000)
      }
    }
  }
}
if (import.meta.url === pathToFileURL(process.argv[1]).href)
  main().catch((e) => {
    console.error(e.message)
    process.exitCode = 1
  })
