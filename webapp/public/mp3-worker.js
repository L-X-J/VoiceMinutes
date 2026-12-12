// The encoder is shipped unmodified as a separate module. See /licenses.txt.
import { Mp3Encoder } from './lamejs.js'

let encoder
self.onmessage = ({ data: samples }) => {
  encoder ??= new Mp3Encoder(1, 16000, 48)
  const bytes = samples ? encoder.encodeBuffer(samples) : encoder.flush()
  self.postMessage(bytes, [bytes.buffer])
}
