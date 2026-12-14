// Transport only. Bodies (including audio) stream through without JSON parsing,
// persistence, request logging, automatic retries or following redirects.
const api = /^(?:dashscope\.aliyuncs\.com|llm-[a-z0-9-]{1,59}\.cn-beijing\.maas\.aliyuncs\.com)$/
const bucket = /^dashscope[a-z0-9-]{0,53}\.oss-cn-beijing\.aliyuncs\.com$/
const result = /^dashscope-result[a-z0-9-]{0,46}\.oss-cn-beijing\.aliyuncs\.com$/
const policy = '/api/v1/uploads?action=getPolicy&model=qwen-audio-3.1-asr-flash-filetrans'
const models = /^\/api\/v1\/models\?language=zh-CN&supports=inference&page_no=(?:[1-9]|[1-4]\d|50)&page_size=20$/
const headers = {
  'Cache-Control': 'no-store',
  'X-Content-Type-Options': 'nosniff',
  'Referrer-Policy': 'no-referrer',
  'Content-Security-Policy': "default-src 'none'; frame-ancestors 'none'",
}
const refuse = (status = 403) => Response.json({ error: '请求未通过校验或上游服务暂不可用' }, { status, headers })

function providerHeaders(url, method, req) {
  const path = url.pathname + url.search
  const auth = req.headers.get('authorization')
  if (api.test(url.hostname)) {
    if (!/^Bearer [!-~]{1,512}$/.test(auth)) return
    if (method === 'GET' && (path === policy || models.test(path) ||
        path === '/compatible-mode/v1/models' || /^\/api\/v1\/tasks\/[\w-]{1,160}$/.test(path))) {
      return { Authorization: auth, Accept: 'application/json' }
    }
    if (method !== 'POST' || !/^application\/json(?:; charset=utf-8)?$/i.test(req.headers.get('content-type'))) return
    const json = { Authorization: auth, 'Content-Type': 'application/json' }
    if (path === '/api/v1/services/audio/asr/transcription') {
      return { ...json, 'X-DashScope-Async': 'enable', 'X-DashScope-OssResourceResolve': 'enable' }
    }
    if (path === '/api/v1/services/aigc/multimodal-generation/generation') {
      return { ...json, 'X-DashScope-SSE': 'disable' }
    }
    return
  }
  // Never allow model credentials, cookies or arbitrary headers to reach OSS.
  if (auth !== null) return
  if (method === 'POST' && bucket.test(url.hostname) && path === '/') {
    const type = req.headers.get('content-type')
    if (/^multipart\/form-data; boundary=[a-f0-9]{32}$/.test(type)) return { 'Content-Type': type }
  }
  if (method === 'GET' && result.test(url.hostname) && url.pathname.length > 1 &&
      (url.searchParams.get('Signature') || url.searchParams.get('x-oss-signature'))) return {}
}

export async function relay(req, send = fetch) {
  const origin = new URL(req.url)
  if (req.method !== 'POST') return refuse(405)
  if (origin.search || req.headers.get('origin') !== origin.origin ||
      (req.headers.get('sec-fetch-site') || 'same-origin') !== 'same-origin') return refuse()
  const method = req.headers.get('x-vm-method')
  const target = req.headers.get('x-vm-target')
  if (!target || target.length > 8192 || !URL.canParse(target)) return refuse()
  const url = new URL(target)
  if (url.protocol !== 'https:' || url.port || url.username || url.password || url.hash) return refuse()
  const forwarded = providerHeaders(url, method, req)
  // Workers exposes a non-null ReadableStream even for Chromium's empty
  // POST with Content-Length: 0. Never forward that stream on an upstream GET.
  if (!forwarded || (method === 'GET' && req.body && req.headers.get('content-length') !== '0')) return refuse()
  try {
    const res = await send(url.href, {
      headers: forwarded, method, body: method === 'POST' ? req.body : undefined,
      redirect: 'manual', signal: req.signal, cache: 'no-store',
    })
    if (res.status >= 300 && res.status < 400) {
      await res.body?.cancel()
      return refuse(502)
    }
    const safe = new Headers(headers)
    safe.set('Content-Type', 'application/octet-stream')
    const delay = res.headers.get('Retry-After')
    if (/^\d{1,3}$/.test(delay)) safe.set('Retry-After', delay)
    return new Response(res.body, { status: res.status, headers: safe })
  } catch {
    return refuse(502)
  }
}

export const onRequest = ({ request }) => relay(request)
