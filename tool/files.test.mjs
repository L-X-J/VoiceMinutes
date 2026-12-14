import assert from 'node:assert/strict'
import { createDecipheriv, pbkdf2Sync, randomBytes } from 'node:crypto'
import { test } from 'node:test'
import '../web/vm_files.js'

// Synthetic PCM and file picker only. Exercise the actual Web Crypto bridge.
const password = '测试' + randomBytes(20).toString('hex')
const ms = 6271
const samples = Uint8Array.from({ length: ms * 32 }, (_, i) => i % 251)
const meeting = { id: 'test-1', title: '虚构会议', audioEncrypted: false, ms }
const metadata = JSON.stringify({ version: 1, meetings: [meeting] })
const backups = { password, metadata, dirs: { 'test-1': 'audio/test-1' } }
let file, filename, chunks, original, fail
const restored = new Map()
const restore = (overrides = {}) => vmFiles.call('restore', { root: 'scratch', password, ...overrides })
const finish = commit => vmFiles.call('finishRestore', { commit })
Object.defineProperty(navigator, 'userActivation', { value: { isActive: true } })
globalThis.showSaveFilePicker = async options => {
  filename = options.suggestedName
  chunks = []
  return {
    createWritable: async () => ({
      write: data => { chunks.push(data) },
      close: () => { file = new Blob(chunks) },
      abort: async () => { chunks = [] },
    }),
  }
}
globalThis.document = {
  createElement: () => ({
    files: [file],
    click() { this.onchange() },
  }),
}
globalThis.vmDB = {
  getInfo: () => ({ ms, original, name: 'import.mp3' }),
  originalInfo: () => ({ size: 4, type: 'audio/mpeg' }),
  async *originalParts() { yield Uint8Array.of(5, 6); yield Uint8Array.of(7, 8) },
  reserve(dir) {
    if (restored.has(dir)) return false
    restored.set(dir, { parts: [] })
    return true
  },
  putChunk(dir, index, bytes, encrypted) {
    assert.equal(encrypted, true)
    if (fail && index === 2) throw Error('QuotaExceededError')
    restored.get(dir).parts[index] = bytes
  },
  setInfo(dir, info) { restored.get(dir).info = info },
  remove: dir => restored.delete(dir),
}
globalThis.vmAudio = {
  call(method, { start, end }) {
    assert.equal(method, 'read')
    return samples.slice(start * 32, end * 32)
  },
}

test('VMB1 wire layout decrypts with independent PBKDF2/AES-GCM reader', async () => {
  await vmFiles.call('backup', backups)
  assert.match(filename, /\.vmb$/)
  const data = Buffer.from(await file.arrayBuffer())
  assert.equal(data.readUInt32BE(), 0x564d4201)
  assert.equal(data.includes(Buffer.from(meeting.title)), false)
  const key = pbkdf2Sync(password, data.subarray(4, 36), 600000, 32, 'sha256')
  let cursor = 36, index = 0n
  function next() {
    const nonce = Buffer.alloc(12)
    nonce.writeUInt32BE(0x564d4201)
    nonce.writeBigUInt64BE(index++, 4)
    const decryptor = createDecipheriv('aes-256-gcm', key, nonce)
    const size = data.readUInt32BE(cursor)
    cursor += 4
    const end = cursor + size
    decryptor.setAAD(nonce)
    decryptor.setAuthTag(data.subarray(end - 16, end))
    const plain = Buffer.concat([decryptor.update(data.subarray(cursor, end - 16)), decryptor.final()])
    cursor = end
    return plain
  }
  assert.equal(next().toString(), metadata)
  assert.equal(next().readUInt32BE(), 1)
  const header = next()
  assert.equal(header.readBigUInt64BE(), BigInt(ms))
  assert.equal(header.subarray(8).toString(), meeting.id)
  for (let start = 0; start < ms; start += 2000) {
    assert.deepEqual(new Uint8Array(next()), samples.slice(start * 32, (start + 2000) * 32))
  }
  assert.equal(next().toString(), 'done')
  assert.equal(cursor, file.size)
})

test('rollback wrong password, tampering, truncated or extra bytes, full disk and metadata failure', async () => {
  await vmFiles.call('backup', backups)
  const good = file
  const bytes = new Uint8Array(await good.arrayBuffer())
  bytes[bytes.length - 2] ^= 1
  await assert.rejects(restore({ password: password + 'x' }))
  for (file of [new Blob([bytes]), good.slice(0, -10), new Blob([good, 'extra'])]) {
    await assert.rejects(restore())
    assert.equal(restored.size, 0)
  }
  file = good
  fail = true
  await assert.rejects(restore(), /Quota/)
  fail = false
  assert.equal(restored.size, 0)
  await restore()
  await finish(false)
  assert.equal(restored.size, 0)
})

test('restore authenticates all frames, encrypts audio and skips existing records', async () => {
  await vmFiles.call('backup', backups)
  const output = JSON.parse(await restore())
  assert.deepEqual(output.meetings, [{ ...meeting, audioEncrypted: true }])
  await finish(true)
  const data = restored.get('scratch/test-1')
  assert.equal(data.info.encrypted, true)
  assert.equal(data.info.count, 4)
  assert.deepEqual(new Uint8Array(Buffer.concat(data.parts)), samples)
  assert.deepEqual(JSON.parse(await restore()).meetings, [])
  await finish(false)
  assert.equal(restored.get('scratch/test-1'), data)
  restored.clear()
})

test('download uses original bytes for imports and PCM WAV for recordings', async () => {
  original = true
  await vmFiles.audio('audio/test-1', '录音')
  assert.equal(filename, '录音.mp3')
  assert.deepEqual(new Uint8Array(await file.arrayBuffer()), Uint8Array.of(5, 6, 7, 8))
  original = false
  await vmFiles.audio('audio/test-1', '录音')
  assert.equal(filename, '录音.wav')
  const wav = Buffer.from(await file.arrayBuffer())
  assert.equal(wav.readUInt32LE(24), 16000)
  assert.equal(wav.readUInt32LE(40), samples.length)
  assert.deepEqual(new Uint8Array(wav.subarray(44)), samples)
})

test('encrypted VMB1 preserves Markdown preferences, independent history and exact source', async () => {
  const minuteSettings = { defaultMinuteMode: 'markdown', markdownPrompt: 'synthetic offline instructions' }
  const updated = { ...meeting, markdown: '## 原文\r\n  ', markdownRevisions: [{ markdown: '# draft', savedAt: '2026-01-01T00:00:00Z' }] }
  const data = { version: 1, meetings: [updated], minuteSettings }
  await vmFiles.call('backup', { ...backups, metadata: JSON.stringify(data) })
  const bytes = Buffer.from(await file.arrayBuffer())
  assert.equal(bytes.includes(Buffer.from(minuteSettings.markdownPrompt)), false)
  assert.equal(bytes.includes(Buffer.from(updated.markdown)), false)
  assert.deepEqual(JSON.parse(await restore()), { ...data, meetings: [{ ...updated, audioEncrypted: true }] })
  await finish(false)
})
