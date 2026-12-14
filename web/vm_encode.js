// One module worker per upload, one encoder across reads. See /licenses.txt.
import { Mp3Encoder } from './vm_lame.js'

const encoder = new Mp3Encoder(1, 16000, 48)
self.onmessage = ({ data }) => {
  const mp3 = data === null
    ? encoder.flush()
    : encoder.encodeBuffer(new Int16Array(data.buffer, data.byteOffset, data.byteLength / 2))
  self.postMessage(new Uint8Array(mp3.buffer, mp3.byteOffset, mp3.length), [mp3.buffer])
}
