// File picker, download and VMB1 framing shared with Android Backups.kt and
// iOS AudioBackup.swift. Local vault keys never leave the browser.
(() => {
  'use strict'
  const utf8 = new TextEncoder()
  const decoder = new TextDecoder('utf-8', { fatal: true })
  const magic = 0x564d4201
  const maxMetadata = 32 * 1024 * 1024
  const validId = id => typeof id === 'string' && /^[a-zA-Z0-9_-]{1,128}$/.test(id)
    && !['_settings', '_voices', '__proto__'].includes(id)
  const check = valid => {
    if (!valid) throw Error('备份或录音不完整')
  }
  const view = data => new DataView(data.buffer, data.byteOffset, data.byteLength)
  function number(value) {
    const bytes = new Uint8Array(4)
    view(bytes).setUint32(0, value)
    return bytes
  }

  function download(name, blob) {
    const anchor = document.createElement('a')
    const url = URL.createObjectURL(blob)
    try {
      anchor.download = name
      anchor.href = url
      anchor.click()
    } finally {
      setTimeout(() => URL.revokeObjectURL(url), 60000)
    }
  }

  async function deliver(data, name, mime, share) {
    const file = new File([data], name, { type: mime })
    if (!share) return download(name, file)
    const files = [file]
    if (!navigator.canShare?.({ files })) throw Error('系统不支持分享此格式')
    try {
      await navigator.share({ files })
    } catch (err) {
      if (err.name !== 'AbortError') throw err
    }
  }

  // Prefer a transactional stream for large recordings and backups. Fallback
  // uses immutable Blob parts so JS doesn't concatenate whole PCM arrays.
  async function save(name, mime, produce) {
    let stream
    if (globalThis.showSaveFilePicker && navigator.userActivation?.isActive) {
      try {
        const handle = await showSaveFilePicker({ suggestedName: name })
        stream = await handle.createWritable()
      } catch (err) {
        if (err.name === 'AbortError') return false
        if (err.name !== 'SecurityError') throw err
      }
    }
    const parts = []
    try {
      await produce(async bytes => {
        if (stream) await stream.write(bytes)
        else parts.push(new Blob([bytes]))
      })
      if (stream) await stream.close()
      else download(name, new Blob(parts, { type: mime }))
      return true
    } catch (err) {
      if (stream) await stream.abort().catch(() => {})
      throw err
    }
  }

  function wav(size) {
    check(size > 0 && size <= 0xffffffff - 36)
    const header = new Uint8Array(44)
    const fields = view(header)
    header.set(utf8.encode('RIFF'))
    header.set(utf8.encode('WAVEfmt '), 8)
    header.set(utf8.encode('data'), 36)
    fields.setUint32(4, size + 36, true)
    fields.setUint32(16, 16, true)
    fields.setUint16(20, 1, true)
    fields.setUint16(22, 1, true)
    fields.setUint32(24, 16000, true)
    fields.setUint32(28, 32000, true)
    fields.setUint16(32, 2, true)
    fields.setUint16(34, 16, true)
    fields.setUint32(40, size, true)
    return header
  }

  async function audio(dir, title) {
    const info = await vmDB.getInfo(dir)
    check(info)
    const base = [...title.replace(/[\\/:*?"<>|\x00-\x1f\u202a-\u202e]/g, '_')
      .replace(/^\.+|[. ]+$/g, '')].slice(0, 48).join('') || '会议录音'
    if (info.original) {
      const original = await vmDB.originalInfo(dir)
      check(original?.size)
      const type = original.type.split(';')[0].toLowerCase()
      const extension = /\.(mp3|aac|flac|ogg|opus|m4a|wav|webm|mp4|aiff|caf)$/i.exec(info.name)?.[1]
        || new Map([['audio/mpeg','mp3'],['audio/mp4','m4a'],['audio/webm','webm'],
          ['audio/wav','wav'],['audio/ogg','ogg'],['audio/flac','flac']]).get(type) || 'bin'
      return save(base + '.' + extension, 'application/octet-stream', async write => {
        let total = 0
        for await (const bytes of vmDB.originalParts(dir)) {
          await write(bytes)
          total += bytes.length
        }
        check(total === original.size)
      })
    }
    return save(base + '.wav', 'audio/wav', async write => {
      await write(wav(info.ms * 32))
      for (let start = 0; start < info.ms; start += 10000) {
        const end = Math.min(start + 10000, info.ms)
        const data = await vmAudio.call('read', { dir, start, end })
        check(data.length === (end - start) * 32)
        await write(data)
      }
    })
  }

  // Independent random salt per archive, monotonic nonces authenticated
  // as additional data. Only a single frame at a time is held in clear.
  async function frames(password, salt) {
    check(typeof password === 'string' && password.length >= 8 && password.length <= 1024)
    const secret = await crypto.subtle.importKey('raw', utf8.encode(password), 'PBKDF2', false, ['deriveKey'])
    const key = await crypto.subtle.deriveKey(
      { name: 'PBKDF2', hash: 'SHA-256', salt, iterations: 600000 }, secret,
      { name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt'],
    )
    let index = 0n
    return async (mode, bytes) => {
      const iv = new Uint8Array(12)
      view(iv).setUint32(0, magic)
      view(iv).setBigUint64(4, index++)
      const result = await crypto.subtle[mode]({ name: 'AES-GCM', iv, additionalData: iv }, key, bytes)
      return new Uint8Array(result)
    }
  }

  function parseMetadata(raw) {
    const { version, meetings } = JSON.parse(raw)
    check(version === 1 && Array.isArray(meetings) && meetings.length <= 50000)
    const records = new Map()
    for (const meeting of meetings) {
      check(validId(meeting.id) && !records.has(meeting.id))
      records.set(meeting.id, meeting)
    }
    return records
  }

  async function backup({ metadata, dirs, password }) {
    const records = parseMetadata(metadata)
    const bytes = utf8.encode(metadata)
    check(bytes.length <= maxMetadata)
    const date = new Date().toISOString().slice(0, 10)
    return save('VoiceMinutes-' + date + '.vmb', 'application/octet-stream', async write => {
      const salt = crypto.getRandomValues(new Uint8Array(32))
      const crypt = await frames(password, salt)
      await write(number(magic))
      await write(salt)
      const frame = async raw => {
        const cipher = await crypt('encrypt', raw)
        const out = new Uint8Array(4 + cipher.length)
        out.set(number(cipher.length))
        out.set(cipher, 4)
        await write(out)
      }
      await frame(bytes)
      await frame(number(records.size))
      for (const [id] of records) {
        const dir = dirs[id]
        check(typeof dir === 'string' && dir.split('/').at(-1) === id)
        let info = await vmDB.getInfo(dir)
        // Existing Web recordings may only have the source Blob. Trigger the
        // same decoder used for ASR before reading exact PCM duration.
        if (info?.lazy) {
          await vmAudio.call('read', { dir, start: 0, end: 1 })
          info = await vmDB.getInfo(dir)
        }
        check(Number.isSafeInteger(info?.ms) && info.ms > 0 && info.ms <= 0x7fffffff)
        const entry = new Uint8Array(8 + id.length)
        view(entry).setBigUint64(0, BigInt(info.ms))
        entry.set(utf8.encode(id), 8)
        await frame(entry)
        for (let start = 0; start < info.ms; start += 2000) {
          const end = Math.min(start + 2000, info.ms)
          const pcm = await vmAudio.call('read', { dir, start, end })
          check(pcm.length === (end - start) * 32)
          await frame(pcm)
        }
      }
      await frame(utf8.encode('done'))
    })
  }

  function selectBackup() {
    return new Promise(resolve => {
      const input = document.createElement('input')
      input.type = 'file'
      input.accept = '.vmb,.vmbackup,application/octet-stream'
      input.onchange = () => resolve(input.files[0] ?? null)
      input.oncancel = () => resolve(null)
      input.click()
    })
  }

  let pending
  async function finishRestore({ commit }) {
    const dirs = pending ?? []
    pending = null
    if (!commit) await Promise.all(dirs.map(dir => vmDB.remove(dir)))
  }

  async function restore({ root, password, existing = [] }) {
    check(!pending)
    const file = await selectBackup()
    if (!file) return null
    check(!pending)
    pending = []
    try {
      let offset = 0
      const take = async size => {
        check(offset + size <= file.size)
        const data = new Uint8Array(await file.slice(offset, offset + size).arrayBuffer())
        check(data.length === size)
        offset += size
        return data
      }
      check(view(await take(4)).getUint32(0) === magic)
      const crypt = await frames(password, await take(32))
      const frame = async limit => {
        const size = view(await take(4)).getUint32(0)
        check(size >= 16 && size <= limit + 16)
        return crypt('decrypt', await take(size))
      }
      const metadata = decoder.decode(await frame(maxMetadata))
      const records = parseMetadata(metadata)
      const { minuteSettings } = JSON.parse(metadata)
      check(view(await frame(4)).getUint32(0) === records.size)
      const skip = new Set(existing)
      const meetings = []
      while (records.size) {
        const entry = await frame(136)
        const ms = Number(view(entry).getBigUint64(0))
        const id = decoder.decode(entry.subarray(8))
        check(records.has(id) && ms > 0 && ms <= 0x7fffffff)
        const meeting = records.get(id)
        records.delete(id)
        const dir = root + '/' + id
        // Authenticate every skipped frame too. Never write to existing audio.
        const write = !skip.has(id) && await vmDB.reserve(dir)
        if (write) pending.push(dir)
        let count = 0
        for (let start = 0; start < ms; start += 2000) {
          const expected = Math.min(ms - start, 2000) * 32
          const pcm = await frame(expected)
          check(pcm.length === expected)
          if (write) await vmDB.putChunk(dir, count++, pcm, true)
        }
        if (write) {
          await vmDB.setInfo(dir, { ms, name: id + '.wav', encrypted: true, chunkMs: 2000, count, original: false })
          meetings.push({ ...meeting, ms, audioEncrypted: true })
        }
      }
      check(decoder.decode(await frame(4)) === 'done' && offset === file.size)
      return JSON.stringify({ version: 1, meetings, minuteSettings })
    } catch (err) {
      await finishRestore({ commit: false })
      throw err
    }
  }

  globalThis.vmFiles = Object.freeze({
    get canShare() { return !!navigator.canShare && !!navigator.share },
    document: deliver,
    audio,
    async call(method, args) {
      switch (method) {
        case 'backup': return backup(args)
        case 'restore': return restore(args)
        case 'finishRestore': return finishRestore(args)
        default: throw Error('不支持该文件操作')
      }
    },
  })
})()
