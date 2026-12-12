import { test } from 'node:test'
import assert from 'node:assert/strict'
import { prepare, verify, hostname } from '../deploy.mjs'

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
  const send = async (url) =>
    url.includes('version.json')
      ? Response.json({ commit: '123' })
      : url.includes('api/poll')
        ? Response.json(
            { error: 'key required' },
            { status: 403, headers: { 'Cache-Control': 'no-store' } },
          )
        : new Response('声笺 · VoiceMinutes')
  await verify(origin, '123', send)
  await assert.rejects(verify(origin, 'stale', send))
  await assert.rejects(
    verify(origin, '123', (url) => (url.includes('api/poll') ? new Response('fallback') : send(url))),
  )
})
