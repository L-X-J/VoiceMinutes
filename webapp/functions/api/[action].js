import { handle } from '../../api.mjs'

export function onRequest({ request }) {
  return handle(request)
}
