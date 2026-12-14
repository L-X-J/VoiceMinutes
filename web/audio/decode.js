// Dedicated worker. Only advance the decoder after durable storage has
// accepted each block. Never construct an AudioBuffer for an entire meeting.
import {ALL_FORMATS, AudioSampleSink, BlobSource, Input} from './mediabunny.min.js';

const rate = 16000;
let block, used, resume;
async function flush() {
  const capacity = block.length;
  const pcm = new Uint8Array(block.buffer, 0, used * 2);
  const ack = new Promise(resolve => { resume = resolve; });
  postMessage({pcm}, [pcm.buffer]);
  await ack;
  block = new Int16Array(capacity);
  used = 0;
}

async function decode({file, chunkMs}) {
  const input = new Input({source: new BlobSource(file), formats: ALL_FORMATS});
  try {
    const track = await input.getPrimaryAudioTrack();
    if (!track || !(await track.canDecode())) throw Error();
    const duration = await track.getDurationFromMetadata();
    if (Number.isFinite(duration)) postMessage({totalMs: Math.round(duration * 1000)});
    block = new Int16Array(rate * chunkMs / 1000);
    used = 0;
    // Area resampling. Integer ticks preserve the fractional input position
    // across packet boundaries (notably 44.1 kHz). Mix before decimation.
    let area = 0, ticks = 0;
    for await (const sample of new AudioSampleSink(track).samples()) {
      try {
        const {numberOfChannels: channels, sampleRate, numberOfFrames: frames} = sample;
        if (sampleRate < 1000 || !channels || channels > 64) throw Error();
        const data = new Float32Array(frames * channels);
        sample.copyTo(data, {format:'f32', planeIndex:0});
        for (let i = 0; i < data.length;) {
          let sum = 0;
          for (let c = 0; c < channels; c++) sum += data[i++];
          let left = rate;
          while (left > 0) {
            const n = Math.min(sampleRate - ticks, left);
            area += sum * n;
            ticks += n;
            left -= n;
            if (ticks === sampleRate) {
              const value = Math.round(area * 32768 / (channels * sampleRate));
              block[used++] = Math.max(-32768, Math.min(32767, value));
              area = ticks = 0;
              if (used === block.length) await flush();
            }
          }
        }
      } finally { sample.close(); }
    }
    // The Dart and native contracts use whole milliseconds.
    used -= used % 16;
    if (used) await flush();
  } finally { input.dispose(); }
  postMessage({done:true});
}

self.onmessage = ({data}) => {
  if (data === 'next') resume();
  else decode(data).catch(() => postMessage({error:true}));
};
