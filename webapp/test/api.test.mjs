import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { Miniflare, convertV4MiniflareOptions } from 'miniflare'
import { Mp3Encoder } from '@breezystack/lamejs'
import { handle, turns } from '../api.mjs'
import { mono } from '../src/encoding.js'
import { wav } from '../src/audio.js'

const origin = 'https://voiceminutes.icxl.net'
const key = 'Bearer test-credential'
function post(path, data, headers = {}) {
  const audio = data instanceof Uint8Array
  const body = audio ? data : JSON.stringify(data)
  return new Request(origin + '/api/' + path, {
    method: 'POST',
    body,
    headers: {
      Origin: origin,
      Authorization: key,
      'Content-Length': String(Buffer.byteLength(body)),
      'Content-Type': audio ? 'audio/wav' : 'application/json',
      ...headers,
    },
  })
}
const sample = {
  length: 16000,
  sampleRate: 16000,
  numberOfChannels: 2,
  getChannelData: (i) => new Float32Array(16000).fill(i ? 0.25 : 0.75),
}
const short = new Uint8Array(wav(sample))
const mp3 = new Mp3Encoder(1, 16000, 48)
const compressed = Buffer.concat(
  [mp3.encodeBuffer(mono(sample, 0, sample.length)), mp3.flush()].map((x) => Buffer.from(x)),
)
const data = {
  upload_dir: 'private/meeting',
  oss_access_key_id: 'temporary',
  policy: 'policy',
  signature: 'signed',
  x_oss_object_acl: 'private',
  x_oss_forbid_overwrite: 'true',
  upload_host: 'https://dashscope-test.oss-cn-beijing.aliyuncs.com',
}
const results = [
  {
    subtask_status: 'SUCCEEDED',
    transcription_url: 'https://example.oss-cn-beijing.aliyuncs.com/signed',
  },
]

test('mono 16 kHz WAV and 48 kbps MP3 conversion', () => {
  assert.equal(short.length, 32044)
  assert.equal(new DataView(short.buffer).getInt16(44, true), 16383)
  assert.ok(compressed.length > 5900 && compressed.length < 7000)
  assert.equal(compressed[0], 255)
})

test('same-origin, route, model, task and workspace checks run before any network operation', async () => {
  let calls = 0
  for (const req of [
    post('submit', short, { Origin: 'https://example.org' }),
    post('poll', { task: 'id' }, { Authorization: '' }),
    post('poll', { task: '../x' }),
    post('poll', { task: 'x' }, { 'X-Workspace': 'test.tld' }),
    post('minutes', { rows: [{}], model: 'other' }),
    post('submit', new Uint8Array(100)),
    post('submit', short, { 'Content-Length': '300000000' }),
    post('other', {}),
    new Request(origin + '/api/poll'),
  ]) {
    const res = await handle(req, () => {
      calls++
    })
    assert.ok([400, 403, 404, 405].includes(res.status))
    assert.equal(res.headers.get('Cache-Control'), 'no-store')
  }
  assert.equal(calls, 0)
})

test('an invalid policy or a non-Aliyun result URL stops the transfer', async () => {
  for (const [req, response] of [
    [post('submit', short), { data: { ...data, upload_host: 'https://evil.invalid' } }],
    [post('submit', short), { data: { ...data, upload_dir: '../path' } }],
    [post('submit', short), { data: { ...data, x_oss_object_acl: 'public-read' } }],
    [
      post('poll', { task: 'sample' }),
      {
        output: {
          task_status: 'SUCCEEDED',
          results: [{ ...results[0], transcription_url: 'https://evil.invalid' }],
        },
      },
    ],
  ]) {
    let calls = 0
    const res = await handle(req, async () => {
      calls++
      return Response.json(response)
    })
    assert.equal(res.status, 400)
    assert.equal(calls, 1)
    assert.doesNotMatch(await res.text(), /evil|Bearer|signed|credential/)
  }
})

test('Node and Workers send the same known-length OSS form, without the API key', async (t) => {
  for (const platform of ['node', 'workerd']) {
    let mime, expected
    const uploads = [],
      requests = []
    async function upstream(req) {
      const url = new URL(req.url)
      requests.push({ path: url.pathname, key: req.headers.get('Authorization') })
      if (url.hostname === new URL(data.upload_host).hostname) {
        const bytes = Buffer.from(await req.arrayBuffer())
        const form = await new Response(bytes, {
          headers: { 'Content-Type': req.headers.get('Content-Type') },
        }).formData()
        const file = form.get('file')
        uploads.push({
          headers: req.headers.get('Content-Length'),
          size: bytes.length,
          mime: file.type,
          audio: Buffer.from(await file.arrayBuffer()),
          fields: [...form.keys()],
          first: bytes.toString('ascii', 0, 130),
          includesKey: bytes.includes(key),
        })
        return new Response('')
      }
      if (url.pathname === '/api/v1/uploads') return Response.json({ data })
      if (url.pathname.endsWith('/transcription'))
        return Response.json({ output: { task_id: 'known-id' } })
      return new Response(null, { status: 500 })
    }
    const mf =
      platform === 'workerd'
        ? new Miniflare(
            convertV4MiniflareOptions({
              cf: false,
              modules: [
                {
                  type: 'ESModule',
                  path: 'handler.mjs',
                  contents:
                    'import {handle} from "./api.mjs"; export default {fetch(req){return handle(req)}}',
                },
                { type: 'ESModule', path: 'api.mjs' },
                { type: 'ESModule', path: 'transport.mjs' },
              ],
              compatibilityDate: '2026-06-01',
              outboundService: upstream,
            }),
          )
        : null
    if (mf) t.after(() => mf.dispose())
    for ([expected, mime] of [
      [short, 'audio/wav'],
      [compressed, 'audio/mpeg'],
    ]) {
      const req = post('submit', expected, { 'Content-Type': mime })
      const result = mf
        ? await mf.dispatchFetch(req.url, {
            method: 'POST',
            headers: Object.fromEntries(req.headers),
            body: expected,
          })
        : await handle(req, (url, options) => upstream(new Request(url, options)))
      assert.deepEqual(await result.json(), { task: 'known-id' }, platform)
      assert.deepEqual(
        requests.splice(0).map((x) => x.key),
        [key, null, key],
      )
      const upload = uploads.shift()
      assert.equal(Number(upload.headers), upload.size)
      assert.equal(upload.mime, mime)
      assert.deepEqual(upload.audio, Buffer.from(expected))
      assert.equal(upload.fields.at(-1), 'file')
      assert.equal(upload.includesKey, false)
      assert.match(upload.first, /\r\nContent-Disposition: form-data; name="OSSAccessKeyId"/)
    }
  }
})

test('polling resumes, downloads the signed result without credentials and sorts turns', async () => {
  const calls = []
  const replies = [
    { output: { task_status: 'PENDING' } },
    { output: { task_status: 'SUCCEEDED', results } },
    {
      transcripts: [
        {
          sentences: [
            { text: '后', begin_time: 2000 },
            { text: '前', begin_time: 1000, speaker_id: 0 },
          ],
        },
      ],
    },
  ]
  const send = (url, opts) => {
    calls.push(opts.headers?.Authorization)
    return Response.json(replies.shift())
  }
  assert.deepEqual(await (await handle(post('poll', { task: 'saved' }), send)).json(), { waiting: true })
  const { rows } = await (await handle(post('poll', { task: 'saved' }), send)).json()
  assert.deepEqual(calls, [key, key, undefined])
  assert.equal(rows[0].speaker, '发言人 0')
  assert.equal(rows[0].start, 1)
  assert.equal(rows[1].text, '后')
  assert.throws(() => turns({ transcripts: [{}, {}] }))
})

test('minutes discard invalid citations and upstream errors are sanitized', async () => {
  const input = { model: 'qwen-plus', rows: [{ speaker: 'A', text: '今天开会' }] }
  const m = {
    summary: '概览',
    decisions: [{ text: '开会', ref: 0 }],
    tasks: [{ text: '跟进', ref: 10 }],
  }
  const res = await handle(post('minutes', input), () =>
    Response.json({ choices: [{ message: { content: JSON.stringify(m) } }] }),
  )
  const output = await res.json()
  assert.equal(output.decisions[0].ref, 0)
  assert.equal(output.tasks[0].ref, null)
  const failure = await handle(
    post('minutes', input),
    () => new Response('upstream ' + key, { status: 401 }),
  )
  assert.doesNotMatch(await failure.text(), /upstream|credential/)
})

test('synthetic examples, declared in the app, exist in the deployment', () => {
  const list = JSON.parse(readFileSync('src/sample.json', 'utf8'))
  for (const item of list) {
    assert.equal(item.sample, true)
    assert.match(item.id, /^demo[0-4]$/)
    assert.ok(readFileSync('public/' + item.id + '.mp3').length > 10000)
  }
})
