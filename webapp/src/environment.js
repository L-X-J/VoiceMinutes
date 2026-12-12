export const offline = Boolean(window.vmAudio) || location.protocol === 'file:'
export const hosted =
  !offline &&
  (import.meta.env.MODE === 'pages' || !['localhost', '127.0.0.1'].includes(location.hostname))
export const relay = hosted ? 'Cloudflare Pages 函数' : '本机服务'
