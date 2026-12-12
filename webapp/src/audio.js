import { mono, compress, compressionThreshold } from './encoding.js'
export async function durationOf(blob) {
  const el = new Audio(),
    src = URL.createObjectURL(blob)
  try {
    return await new Promise((resolve, reject) => {
      const timeout = setTimeout(fail, 30000)
      function fail() {
        clearTimeout(timeout)
        reject(new Error('无法读取录音，请尝试 MP3、M4A 或 WAV 文件'))
      }
      function check() {
        if (Number.isFinite(el.duration) && el.duration > 0) {
          clearTimeout(timeout)
          resolve(el.duration)
        }
      }
      el.onloadedmetadata = () => {
        check()
        if (el.duration === Infinity) el.currentTime = 1e10
      }
      el.ondurationchange = check
      el.onerror = fail
      el.src = src
    })
  } finally {
    el.removeAttribute('src')
    el.load()
    URL.revokeObjectURL(src)
  }
}
export async function decode(blob) {
  const context = new OfflineAudioContext(1, 1, 16000)
  return context.decodeAudioData(await blob.arrayBuffer())
}
export function peaks(buffer, count = 640) {
  const pcm = buffer.getChannelData(0)
  const size = Math.max(1, Math.floor(pcm.length / count))
  const values = Array.from({ length: count }, (_, i) => {
    let total = 0
    for (let j = i * size; j < (i + 1) * size; j += 8) total += Math.abs(pcm[j] || 0)
    return total
  })
  const top = Math.max(0.001, values.slice().sort((a, b) => b - a)[Math.floor(count * 0.015)])
  return values.map((n) => Math.min(1, n / top))
}
export function wav(buffer) {
  const n = buffer.length
  if (n > 7200 * 16000 || buffer.sampleRate !== 16000) throw Error('需要 2 小时以内的录音')
  const out = new ArrayBuffer(44 + 2 * n),
    v = new DataView(out)
  function tag(offset, s) {
    for (let i = 0; i < s.length; i++) v.setUint8(i + offset, s.charCodeAt(i))
  }
  tag(0, 'RIFF')
  tag(8, 'WAVEfmt ')
  tag(36, 'data')
  for (const [k, val] of [
    [4, n * 2 + 36],
    [16, 16],
    [24, 16000],
    [28, 32000],
    [40, n * 2],
  ])
    v.setUint32(k, val, true)
  for (const [k, val] of [
    [20, 1],
    [22, 1],
    [32, 2],
    [34, 16],
  ])
    v.setUint16(k, val, true)
  const samples = mono(buffer, 0, n)
  for (let i = 0; i < n; i++) v.setInt16(44 + i * 2, samples[i], true)
  return out
}
export async function generate(m, config, update, status, signal, blob) {
  async function post(path, body) {
    const res = await fetch('./api/' + path, {
      signal,
      method: 'POST',
      headers: { Authorization: 'Bearer ' + config.key, 'X-Workspace': config.workspace },
      redirect: 'error',
      credentials: 'omit',
      body: body instanceof Blob ? body : JSON.stringify(body),
    })
    if (!res.headers.get('Content-Type')?.includes('json'))
      throw Error(
        res.status === 413 ? '上传文件过大，请使用本机版' : '转写服务未响应，请检查网络和站点部署',
      )
    const data = await res.json()
    if (!res.ok) throw Error(data.error || '百炼请求失败')
    return data
  }
  let { rows, task } = m
  if (!rows.length) {
    if (!task) {
      status('在此浏览器解码录音')
      const buffer = await decode(blob)
      signal.throwIfAborted()
      if (buffer.duration > 7200 || buffer.sampleRate !== 16000) throw Error('需要 2 小时以内的录音')
      const bytes =
        buffer.duration >= compressionThreshold
          ? await compress(buffer, status, signal)
          : new Blob([wav(buffer)], { type: 'audio/wav' })
      signal.throwIfAborted()
      status('上传录音并提交转写 · ' + (bytes.size / 1e6).toFixed(1) + ' MB')
      task = (await post('submit', bytes)).task
      await update({ task })
    }
    for (let i = 0; i < 720; i++) {
      status('等待百炼转写 · 第 ' + (i + 1) + ' 次查询')
      const result = await post('poll', { task })
      if (result.failed) {
        await update({ task: null })
        throw Error('转写失败，请检查百炼任务记录')
      }
      if (result.rows) {
        rows = result.rows
        await update({ rows, task: null })
        break
      }
      await new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          signal.removeEventListener('abort', stop)
          resolve()
        }, 5000)
        function stop() {
          clearTimeout(timer)
          reject(signal.reason)
        }
        signal.addEventListener('abort', stop, { once: true })
        if (signal.aborted) stop()
      })
    }
    if (!rows.length) throw Error('已保留任务，可稍后继续查询')
  }
  status('提取决议与待办')
  await update(await post('minutes', { model: config.model, rows }))
}
