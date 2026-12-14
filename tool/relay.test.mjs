import test from 'node:test'
import assert from 'node:assert/strict'
import { relay } from '../functions/api/relay.js'

const origin = 'https://voiceminutes.icxl.net'
const base = 'https://dashscope.aliyuncs.com'
const auth = { authorization: 'Bearer example' }
const policy = '/api/v1/uploads?action=getPolicy&model=qwen-audio-3.1-asr-flash-filetrans'
const oss = 'https://dashscope-file.oss-cn-beijing.aliyuncs.com/'
const output = 'https://dashscope-result-bj.oss-cn-beijing.aliyuncs.com/result?Signature=example'
const multipart = { 'content-type': 'multipart/form-data; boundary=' + 'a'.repeat(32) }

function request(target, headers = {}, method = 'GET', body) {
  return new Request(origin + '/api/relay', {
    method: 'POST', body,
    headers: { origin, 'x-vm-target': target, 'x-vm-method': method, ...headers },
  })
}

test('enforce exact endpoint, method, origin, object storage scope and auth', async () => {
  let count = 0
  for (const req of [
    request(base + policy), request(base + policy, { ...auth, origin: 'https://example.com' }),
    request(base + policy, { ...auth, 'sec-fetch-site': 'cross-site' }),
    request(base + '/api/v1/tasks/id?param=', auth),
    request(base + '/api/v1/tasks/id', auth, 'DELETE'),
    request(base + '/compatible-mode/v1/chat/completions', auth, 'POST'),
    request('https://llm-x.cn-beijing.maas.aliyuncs.com.evil.test' + policy, auth),
    request('https://evil.test@dashscope.aliyuncs.com' + policy, auth),
    request('http://dashscope.aliyuncs.com' + policy, auth),
    request('https://dashscope.aliyuncs.com:444' + policy, auth),
    request('https://api.deepseek.com/chat/completions', auth, 'POST'),
    request(oss, { ...multipart, ...auth }, 'POST'),
    request(oss + 'path', multipart, 'POST'),
    request(output, auth), request(output.split('?')[0]),
    request(output.replace('dashscope-result-bj', 'other')),
  ]) {
    assert.equal((await relay(req, () => count++)).status, 403)
  }
  assert.equal(count, 0)
})

test('forward only provider headers and do not relay upstream redirect or cookie', async () => {
  const url = base + policy
  let count = 0
  const response = await relay(request(url, { ...auth, cookie: 'ignored' }), async (target, init) => {
    count++
    assert.equal(target, url)
    assert.equal(init.method, 'GET')
    assert.equal(init.redirect, 'manual')
    assert.deepEqual(init.headers, { Authorization: auth.authorization, Accept: 'application/json' })
    return Response.redirect('https://example.com')
  })
  assert.equal(count, 1)
  assert.equal(response.status, 502)
  assert.equal(response.headers.get('location'), null)
  assert.equal(response.headers.get('cache-control'), 'no-store')
})

test('stream multipart, result and workspace requests', async () => {
  for (const req of [
    request(oss, multipart, 'POST', 'synthetic audio'),
    request(output),
    request('https://llm-123.cn-beijing.maas.aliyuncs.com/api/v1/tasks/id', auth),
    request(base + '/api/v1/models?language=zh-CN&supports=inference&page_no=50&page_size=20', auth),
  ]) {
    const res = await relay(req, async (url, init) => {
      if (url === oss || url === output) assert.equal(init.headers.Authorization, undefined)
      if (url === oss) assert.equal(await new Response(init.body).text(), 'synthetic audio')
      return new Response('response', { headers: { 'set-cookie': 'no', 'content-type': 'text/html' } })
    })
    assert.equal(res.status, 200)
    assert.equal(await res.text(), 'response')
    assert.equal(res.headers.get('set-cookie'), null)
    assert.equal(res.headers.get('content-type'), 'application/octet-stream')
  }
})

test('accept a Workers empty POST stream but no payload for an upstream GET', async () => {
  const target = base + policy
  const empty = request(target, { ...auth, 'content-length': '0' }, 'GET', new Uint8Array())
  assert.ok(empty.body)
  const response = await relay(empty, async (url, init) => {
    assert.equal(url, target)
    assert.equal(init.method, 'GET')
    assert.equal(init.body, undefined)
    return Response.json({})
  })
  assert.equal(response.status, 200)
  const extra = request(target, { ...auth, 'content-length': '1' }, 'GET', 'x')
  assert.equal((await relay(extra, assert.fail)).status, 403)
})
