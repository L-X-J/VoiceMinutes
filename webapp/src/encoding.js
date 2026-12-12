export const compressionThreshold = 5 * 60

export function mono(buffer, start, length) {
  const samples = new Int16Array(length)
  const channels = Array.from({ length: buffer.numberOfChannels }, (_, i) => buffer.getChannelData(i))
  for (let i = 0; i < length; i++) {
    let sum = 0
    for (const c of channels) sum += c[start + i]
    samples[i] = Math.max(-1, Math.min(1, sum / channels.length)) * 32767
  }
  return samples
}

// Keep a single PCM chunk in flight. Never clone the full AudioBuffer to the worker.
export async function compress(buffer, status, signal) {
  const worker = new Worker('./mp3-worker.js', { type: 'module' })
  try {
    return await new Promise((resolve, reject) => {
      const parts = []
      const stop = () => reject(signal.reason)
      let offset = 0,
        flushing = false
      function next() {
        if (signal.aborted) return stop()
        if (offset >= buffer.length) {
          flushing = true
          worker.postMessage(null)
          return
        }
        const samples = mono(buffer, offset, Math.min(16000 * 5, buffer.length - offset))
        offset += samples.length
        worker.postMessage(samples, [samples.buffer])
      }
      worker.onerror = () => reject(Error('压缩失败，请刷新网页重试，或使用本机版'))
      worker.onmessage = ({ data }) => {
        if (data.length) parts.push(data)
        if (flushing) {
          resolve(new Blob(parts, { type: 'audio/mpeg' }))
          return
        }
        status('在此浏览器压缩 MP3 · ' + Math.floor((100 * offset) / buffer.length) + '%')
        next()
      }
      signal.addEventListener('abort', stop, { once: true })
      next()
    })
  } finally {
    worker.terminate()
  }
}
