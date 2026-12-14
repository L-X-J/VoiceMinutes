import { createHash } from 'node:crypto'
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { prepare, preflight, verify, hostname } from './pages-deploy.mjs'

const id = 'a'.repeat(32)
const site = { name: 'voiceminutes', subdomain: 'voiceminutes-123.pages.dev', production_branch: 'main' }
const project = 'accounts/' + id + '/pages/projects'
const domainPath = project + '/voiceminutes/domains'
function mock() {
  const state = { domains: [], records: [], writes: [], paths: [] }
  async function cf(path, body) {
    state.paths.push(path)
    if (body) state.writes.push([path, body])
    if (path === 'zones?name=icxl.net')
      return [{ name: 'icxl.net', status: 'active', id: 'z', account: { id } }]
    if (path === 'accounts?per_page=2') return [{ id }]
    if (path === project + '/voiceminutes') return state.site
    if (path === project && body) {
      state.site = site
      return site
    }
    if (path === domainPath) {
      if (body) state.domains.push(body)
      return state.domains
    }
    if (path === 'zones/z/dns_records?name=' + hostname) return state.records
    if (path === 'zones/z/dns_records' && body) {
      state.records.push(body)
      return body
    }
    throw Error('Unexpected API call: ' + path)
  }
  return { cf, state }
}

test('first deployment creates and binds only the requested CNAME, and is idempotent', async () => {
  const { state, cf } = mock()
  assert.deepEqual(await prepare(cf, true), { accountId: id, subdomain: site.subdomain })
  assert.deepEqual(state.writes, [
    [project, { name: 'voiceminutes', production_branch: 'main' }],
    [domainPath, { name: 'voiceminutes.icxl.net' }],
    [
      'zones/z/dns_records',
      { type: 'CNAME', name: 'voiceminutes.icxl.net', content: site.subdomain, proxied: true, ttl: 1 },
    ],
  ])
  await prepare(cf, true)
  assert.equal(state.writes.length, 3)
})

test('normal releases require no DNS permission and cannot create projects', async () => {
  const { state, cf } = mock()
  await assert.rejects(prepare(cf, false), /setup/)
  state.site = site
  state.domains = [{ name: hostname }]
  await prepare(cf, false, id)
  assert.ok(state.paths.every((p) => !p.startsWith('zones')))
  assert.equal(state.writes.length, 0)
})

test('an occupied hostname or unrelated project is left intact', async () => {
  for (const config of [
    { records: [{ name: hostname, type: 'A' }] },
    { site, records: [{ name: hostname, type: 'CNAME', content: 'another.pages.dev' }] },
    { site: { ...site, canonical_deployment: { id: 'other' } } },
    { site: { ...site, source: { type: 'github' } } },
  ]) {
    const { state, cf } = mock()
    Object.assign(state, config)
    await assert.rejects(prepare(cf, true))
    assert.equal(state.writes.length, 0)
  }
})

test('verification requires the matching release, real HTML and a protected API', async () => {
  const origin = 'https://' + hostname
  const expected = {
    commit: '123', version: '1.1.2', build_number: '11', tag: 'v1.1.2',
    resources: { 'main.dart.js': createHash('sha256').update('application').digest('hex') },
  }
  const send = async (url) =>
    url.includes('version.json')
      ? Response.json(expected)
      : url.includes('api/relay')
        ? Response.json(
            { error: 'key required' },
            { status: 403, headers: { 'Cache-Control': 'no-store' } },
          )
        : new Response(url.endsWith('main.dart.js') ? 'application' : 'flutter_bootstrap.js')
  await verify(origin, expected, send)
  for (const stale of [{ commit: 'stale' }, { version: '1.1.1' }, { build_number: '10' }, { tag: null }]) {
    await assert.rejects(verify(origin, { ...expected, ...stale }, send), /revision/)
  }
  for (const path of ['main.dart.js', 'api/relay', 'meeting/pages-check']) {
    await assert.rejects(
      verify(origin, expected, (url) => (url.endsWith(path) ? new Response('fallback') : send(url))),
    )
  }
})

test('first setup preflight checks the exact hostname and never writes', async () => {
  const { state, cf } = mock()
  assert.match(await preflight(cf, true, id), /Initial setup required/)
  assert.equal(state.paths.at(-1), 'zones/z/dns_records?name=' + hostname)
  assert.equal(state.site, undefined)
  state.records = [{ type: 'A' }]
  await assert.rejects(preflight(cf, true, id), /Domain already in use/)
  await assert.rejects(preflight(path => {
    if (path.includes('/dns_records')) throw Error('Cloudflare HTTP 403')
    return cf(path)
  }, true, id), /403/)
  assert.deepEqual(state.writes, [])
})

test('read-only preflight distinguishes a configured site from a missing binding', async () => {
  const { state, cf } = mock()
  state.site = site
  assert.match(await preflight(cf, true, id), /Initial setup required/)
  state.domains.push({ name: hostname })
  assert.match(await preflight(cf, false, id), /custom domain readable/)
  assert.deepEqual(state.writes, [])
})
