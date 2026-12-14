// The AudioContext resamples the capture stream to 16 kHz mono. Transfer
// batches of 100 ms for level metering, with a final flush on stop.
class Capture extends AudioWorkletProcessor {
  constructor() {
    super();
    this.samples = new Int16Array(1600);
    this.used = 0;
    this.port.onmessage = ({data}) => {
      if (data === 'stop') {
        this.stopping = true;
        if (this.used) this.flush();
        this.port.postMessage(null);
      }
    };
  }
  flush() {
    const pcm = this.samples.subarray(0, this.used);
    this.port.postMessage(pcm, [pcm.buffer]);
    this.used = 0;
    this.samples = new Int16Array(1600);
  }
  process(inputs) {
    if (this.stopping) return false;
    const input = inputs[0][0];
    if (input) {
      for (let i = 0; i < input.length; i++) {
        this.samples[this.used++] = Math.max(-32768, Math.min(32767, input[i] * 32768));
        if (this.used === this.samples.length) this.flush();
      }
    }
    return true;
  }
}
registerProcessor('voice-minutes-capture', Capture);
