import { execFileSync } from 'node:child_process'
import { readFile, writeFile } from 'node:fs/promises'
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
    ? 'Zone DNS Edit'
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

export async function verify(origin, revision, send = fetch) {
  const get = (path, options) =>
    send(origin + path, { redirect: 'error', signal: AbortSignal.timeout(12000), ...options })
  const version = await get('/version.json?revision=' + revision)
  check(version.ok && (await version.json()).commit === revision, 'Deployed revision does not match')
  const page = await get('/')
  check(page.ok && (await page.text()).includes('声笺 · VoiceMinutes'), 'Missing application HTML')
  const probe = await get('/api/poll', { method: 'POST', headers: { Origin: origin }, body: '{}' })
  check(
    probe.status === 403 &&
      probe.headers.get('Cache-Control')?.includes('no-store') &&
      (await probe.json()).error,
    'Missing Pages Functions or authorization check',
  )
}

async function main() {
  check(
    process.env.CLOUDFLARE_API_TOKEN,
    'Missing CLOUDFLARE_API_TOKEN. Add it under GitHub Actions repository secrets.',
  )
  const sha = execFileSync('git', ['rev-parse', 'HEAD'], { encoding: 'utf8' }).trim()
  check(
    !process.env.GITHUB_SHA || process.env.GITHUB_SHA === sha,
    'Checkout must correspond to the event commit',
  )
  await readFile('dist/index.html')
  const { accountId, subdomain } = await prepare(
    cloudflare,
    process.argv.includes('--setup'),
    process.env.CLOUDFLARE_ACCOUNT_ID,
  )
  const version = {
    commit: sha,
    tag: process.env.GITHUB_REF_TYPE === 'tag' ? process.env.GITHUB_REF_NAME : null,
  }
  await writeFile('dist/version.json', JSON.stringify(version) + '\n')
  execFileSync(
    './node_modules/.bin/wrangler',
    ['pages', 'deploy', 'dist', '--project-name', project, '--branch', branch, '--commit-hash', sha],
    {
      stdio: 'inherit',
      env: { ...process.env, CLOUDFLARE_ACCOUNT_ID: accountId, WRANGLER_SEND_METRICS: 'false' },
    },
  )
  for (const host of [subdomain, hostname]) {
    const origin = 'https://' + host
    for (let i = 0; ; i++) {
      try {
        await verify(origin, sha)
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
