export class Issue extends Error {}
export function requireValue(ok, msg = '百炼响应格式异常，请核对任务记录和用量') {
  if (!ok) throw new Issue(msg)
}
export async function readJSON(stream, limit) {
  const reader = stream.getReader()
  const decoder = new TextDecoder()
  let total = 0,
    text = ''
  while (true) {
    const { value, done } = await reader.read()
    if (done) break
    total += value.byteLength
    if (total > limit) {
      await reader.cancel()
      throw new Issue('数据过大')
    }
    text += decoder.decode(value, { stream: true })
  }
  return JSON.parse(text + decoder.decode())
}

// OSS requires Content-Disposition first, a known length, and the file last.
// Stream audio through the edge without constructing a second, full-size form.
export async function multipart(audio, fields, name) {
  const boundary = crypto.randomUUID()
  let head = ''
  for (const [k, v] of Object.entries(fields)) {
    requireValue(typeof v === 'string' && /^[!-~]+$/.test(v), '临时上传凭证无效')
    head += '--' + boundary + '\r\nContent-Disposition: form-data; name="' + k + '"\r\n\r\n' + v + '\r\n'
  }
  head +=
    '--' +
    boundary +
    '\r\nContent-Disposition: form-data; name="file"; filename="' +
    name +
    '"\r\nContent-Type: ' +
    audio.type +
    '\r\n\r\n'
  const encoder = new TextEncoder()
  const prefix = encoder.encode(head),
    suffix = encoder.encode('\r\n--' + boundary + '--\r\n')
  const length = prefix.length + audio.size + suffix.length
  const headers = { 'Content-Type': 'multipart/form-data; boundary=' + boundary }
  const isEdge = typeof FixedLengthStream !== 'undefined'
  const stream = isEdge ? new FixedLengthStream(length) : new TransformStream()
  if (!isEdge) headers['Content-Length'] = String(length)
  async function pipe() {
    const writer = stream.writable.getWriter()
    try {
      await writer.write(prefix)
      let total = 0
      for await (const chunk of audio.body) {
        total += chunk.byteLength
        requireValue(total <= audio.size, '录音大小不匹配')
        await writer.write(chunk)
      }
      requireValue(total === audio.size, '录音传输不完整')
      await writer.write(suffix)
      await writer.close()
    } catch (e) {
      await writer.abort(e).catch(() => {})
      throw e
    }
  }
  const transfer = pipe()
  transfer.catch(() => {}) // The receiving fetch may reject before consuming the stream.
  return {
    options: { method: 'POST', headers, body: stream.readable, ...(!isEdge && { duplex: 'half' }) },
    transfer,
  }
}

export async function audioBody(req) {
  const type = req.headers.get('Content-Type')
  const size = Number(req.headers.get('Content-Length'))
  const wav = type === 'audio/wav'
  requireValue(
    (wav || type === 'audio/mpeg') &&
      Number.isSafeInteger(size) &&
      size > 44 &&
      size <= (wav ? 44 + 7200 * 32000 : 45000000),
    '需要两小时以内的 WAV 或 MP3',
  )
  const reader = req.body.getReader(),
    lead = new Uint8Array(12)
  let offset = 0,
    rest
  while (offset < lead.length) {
    const { done, value } = await reader.read()
    requireValue(!done, '录音传输不完整')
    const n = Math.min(value.length, lead.length - offset)
    lead.set(value.subarray(0, n), offset)
    rest = value.subarray(n)
    offset += n
  }
  reader.releaseLock()
  requireValue(
    wav
      ? /^RIFF[\s\S]{4}WAVE$/.test(String.fromCharCode(...lead))
      : lead[0] === 255 && (lead[1] & 224) === 224,
    '无法识别录音格式',
  )
  async function* chunks() {
    yield lead
    if (rest.length) yield rest
    yield* req.body
  }
  return { size, type, ext: wav ? 'wav' : 'mp3', body: chunks() }
}
