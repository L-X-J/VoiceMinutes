// Web implementation of the shared vm/audio contract. Time values are integer
// milliseconds, storage holds signed little-endian mono PCM16 at 16 kHz.
(() => {
  'use strict';
  const base = new URL('audio/', document.currentScript.src);
  const chunkMs = 5000;
  const bytesPerMs = 32;
  const db = () => globalThis.vmDB;
  const badFile = () => Error('无法解码音频，请选择浏览器支持的 WAV、MP3、M4A 或 WebM 文件');
  let shared, importing;

  window.addEventListener('dragover', e => {
    if (e.dataTransfer.types.includes('Files')) e.preventDefault();
  });
  window.addEventListener('drop', e => {
    if (!e.dataTransfer.files.length) return;
    e.preventDefault();
    shared = e.dataTransfer.files[0];
    window.dispatchEvent(new Event('vm-drop'));
  });
  function pick() {
    return new Promise(resolve => {
      const input = document.createElement('input');
      input.type = 'file';
      input.accept = 'audio/*,.mp3,.wav,.m4a,.aac,.webm,.ogg,.flac,.mp4';
      input.hidden = true;
      const finish = file => {
        input.remove();
        resolve(file);
      };
      input.oncancel = () => finish(null);
      input.onchange = () => finish(input.files[0]);
      document.body.append(input);
      input.click();
    });
  }

  function decode(dir, file, info, job) {
    const worker = new Worker(new URL('decode.js', base), {type:'module'});
    return new Promise((resolve, reject) => {
      worker.onerror = () => reject(badFile());
      worker.onmessage = async ({data}) => {
        try {
          if (data.error || job.cancelled) throw badFile();
          if (data.done) return resolve();
          if (data.totalMs) job.totalMs = data.totalMs;
          if (!data.pcm) return;
          await db().putChunk(dir, info.count++, data.pcm, info.encrypted);
          info.ms += data.pcm.length / bytesPerMs;
          job.processedMs = info.ms;
          worker.postMessage('next');
        } catch (e) { reject(e); }
      };
      worker.postMessage({file, chunkMs});
    }).finally(() => worker.terminate());
  }

  async function importBlob(dir, file, encrypted = true, legacy = null, job = {}) {
    if (!file?.size) throw badFile();
    Object.assign(job, {stage:'正在分块解码录音', totalMs:0, processedMs:0});
    if (!legacy) importing = job;
    const name = legacy?.name || file.name || '导入的录音';
    const info = {ms:0, name, encrypted, chunkMs, count:0, original:true};
    try {
      await decode(dir, file, info, job);
      if (!info.ms) throw badFile();
      if (!legacy) {
        job.stage = '正在保存原始音频';
        await db().putOriginal(dir, file, encrypted, () => {
          if (job.cancelled) throw Error('已取消导入');
        });
      } else {
        // Browser media metadata and sample duration may differ slightly.
        // Keep old transcript offsets and avoid silently accepting data loss.
        if (legacy.ms > info.ms + 1500) throw badFile();
        info.ms = legacy.ms || info.ms;
        info.legacy = true;
      }
      if (job.cancelled) return null;
      await db().setInfo(dir, info);
      return info;
    } catch (e) {
      if (job.cancelled) return null;
      throw e;
    } finally {
      if (importing === job) importing = null;
    }
  }

  const pending = new Map();
  const removing = new Map();
  const audioId = dir => dir.split('/').pop();
  async function ensureDecoded(dir) {
    const id = audioId(dir);
    if (removing.has(id)) throw Error('正在删除录音');
    if (!pending.has(id)) {
      const job = {};
      job.done = (async () => {
        const info = await db().getInfo(dir);
        if (!info) throw Error('本机录音不存在，请检查浏览器数据或从备份恢复');
        if (!info.lazy) return info;
        const file = await db().getOriginal(dir);
        if (!job.cancelled) return importBlob(dir, file, info.encrypted, info, job);
      })().finally(() => pending.delete(id));
      pending.set(id, job);
    }
    const result = await pending.get(id).done;
    if (!result) throw Error('录音解码已取消');
    return result;
  }

  // Wait for an in-flight encrypted write before deleting the IndexedDB
  // range, otherwise a worker can recreate orphan chunks after deletion.
  function remove(dir) {
    const id = audioId(dir);
    if (removing.has(id)) return removing.get(id);
    const done = (async () => {
      if (player && audioId(player.dir) === id) stopPlayer();
      const job = pending.get(id);
      if (job) {
        job.cancelled = true;
        await job.done.catch(() => {});
      }
      await db().remove(dir);
    })().finally(() => removing.delete(id));
    removing.set(id, done);
    return done;
  }

  async function read({dir, start, end}, info) {
    if (!info) info = await ensureDecoded(dir);
    if (!Number.isInteger(start) || !Number.isInteger(end) ||
        start < 0 || end < start || end > info.ms) throw Error('音频区间无效');
    const output = new Uint8Array((end - start) * bytesPerMs);
    for (let i = Math.floor(start / info.chunkMs); i * info.chunkMs < end; i++) {
      if (info.legacy && i >= info.count) break;
      const part = await db().getChunk(dir, i);
      const ms = i * info.chunkMs;
      const a = Math.max(0, start - ms) * bytesPerMs;
      const b = Math.min(info.chunkMs, end - ms) * bytesPerMs;
      if (!part || (part.length < b && !(info.legacy && i === info.count - 1))) {
        throw Error('录音分块不完整，请从备份恢复');
      }
      output.set(part.subarray(a, b), Math.max(0, ms - start) * bytesPerMs);
    }
    return output;
  }

  // Schedule a short rolling window of AudioBuffers. No full PCM copy and
  // no object URL of plaintext audio. A seek invalidates in-flight reads.
  let player, context, gain, volume = 1;
  function stopPlayer() {
    const last = player;
    player = null;
    if (last) for (const node of last.nodes) node.stop();
  }
  async function queue(p) {
    const start = p.next;
    const end = Math.min(start + p.info.chunkMs, p.end);
    const pcm = await read({dir:p.dir,start,end}, p.info);
    if (player !== p) return;
    const samples = new Int16Array(pcm.buffer);
    const buffer = context.createBuffer(1, samples.length, 16000);
    const data = buffer.getChannelData(0);
    for (let i = 0; i < samples.length; i++) data[i] = samples[i] / 32768;
    const node = context.createBufferSource();
    node.buffer = buffer;
    node.playbackRate.value = p.speed;
    node.connect(gain);
    const when = Math.max(context.currentTime, p.until);
    if (when !== p.until || p.origin === undefined) {
      p.origin = when - start / (1000 * p.speed);
    }
    p.until = when + buffer.duration / p.speed;
    p.next = end;
    p.nodes.add(node);
    node.onended = () => {
      p.nodes.delete(node);
      loadAhead(p);
    };
    node.start(when);
  }
  async function loadAhead(p) {
    if (p.loading || p.error || player !== p) return;
    p.loading = true;
    try {
      while (player === p && p.nodes.size < 3 && p.next < p.end) await queue(p);
    } catch (_) { p.error = '播放中断，请检查本地录音'; }
    finally { p.loading = false; }
  }
  async function play({dir, ms, speed = 1, endMs}) {
    stopPlayer();
    if (!context) {
      context = new AudioContext();
      gain = context.createGain();
      gain.gain.value = volume;
      gain.connect(context.destination);
    }
    const p = player = {dir, speed, next:ms, nodes:new Set(), until:0};
    await context.resume();
    p.info = await ensureDecoded(dir);
    if (player !== p) return;
    p.end = Math.min(endMs ?? p.info.ms, p.info.ms);
    if (!Number.isInteger(p.end) || ms < 0 || ms >= p.end) throw Error('录音播放范围无效');
    await queue(p);
    void loadAhead(p);
  }
  function position() {
    if (!player?.info) return {ms:0, playing:false};
    const {origin, speed, next, end, error} = player;
    const ms = Math.min(next, Math.round((context.currentTime - origin) * 1000 * speed));
    return {ms:Math.max(0, ms), playing:!error && ms < end, error:error || ''};
  }

  // Keep at most four pending writes. A stalled or full disk must stop
  // capture explicitly instead of losing audio while the timer keeps going.
  let mic;
  function status() {
    if (!mic) return {dir:'', state:'idle', ms:0, level:0};
    const {state,dir,ms,level,error} = mic;
    return {state,dir,ms,level,error};
  }
  function saveBlock(m) {
    const pcm = new Uint8Array(m.samples.buffer, 0, m.used * 2);
    m.used = 0;
    m.samples = new Int16Array(chunkMs * 16);
    m.pending++;
    m.writes = m.writes.then(async () => {
      if (m.failed) return;
      const {info} = m;
      await db().putChunk(m.dir, info.count, pcm, info.encrypted);
      const updated = {...info, count:info.count + 1, ms:info.ms + pcm.length / bytesPerMs};
      await db().setInfo(m.dir, updated);
      m.info = updated;
    }).catch(() => {
      m.failed = true;
      void finish(m, '录音写入失败，请检查浏览器剩余空间。仅保留已保存的片段。');
    }).finally(() => m.pending--);
    if (m.pending > 4) void finish(m, '存储速度过慢，录音已停止');
  }
  function capture(m, samples) {
    if (!samples) return m.flushed?.();
    if (m.failed || m.state === 'idle') return;
    let peak = 0;
    for (const s of samples) {
      peak = Math.max(peak, Math.abs(s));
      m.samples[m.used++] = s;
      if (m.used === m.samples.length) saveBlock(m);
    }
    m.ms += samples.length / 16;
    m.level = Math.min(1, Math.sqrt(peak / 32768));
  }
  async function start({dir, encrypted = true}) {
    if (mic) throw Error('请先结束当前录音');
    if (!navigator.mediaDevices?.getUserMedia || !window.AudioWorkletNode) {
      throw Error('录音需要 HTTPS 或本机地址，请使用支持 AudioWorklet 的浏览器');
    }
    let stream, ctx;
    try {
      ctx = new AudioContext({sampleRate:16000});
      stream = await navigator.mediaDevices.getUserMedia({audio:{channelCount:1}});
      await ctx.audioWorklet.addModule(new URL('capture.js', base));
      const node = new AudioWorkletNode(ctx, 'voice-minutes-capture', {
        channelCount:1, channelCountMode:'explicit',
      });
      const info = {ms:0, name:'录音.wav', encrypted, chunkMs, count:0, original:false};
      await db().setInfo(dir, info);
      const m = mic = {
        dir, ctx, node, stream, info, state:'recording', ms:0, level:0,
        samples:new Int16Array(chunkMs * 16), used:0, pending:0, writes:Promise.resolve(),
      };
      node.port.onmessage = ({data}) => capture(m, data);
      node.onprocessorerror = () => void finish(m, '音频处理已中断');
      const track = stream.getAudioTracks()[0];
      track.onended = () => void finish(m, '麦克风已断开');
      // Do not keep an apparently live timer when the OS interrupts capture.
      track.onmute = () => {
        if (m.state === 'recording') void finish(m, '麦克风已被系统中断，请检查已保存的录音');
      };
      ctx.onstatechange = () => {
        if (ctx.state === 'interrupted') void finish(m, '系统已中断录音，请检查已保存的录音');
      };
      ctx.createMediaStreamSource(stream).connect(node).connect(ctx.destination);
      await ctx.resume();
    } catch (e) {
      mic = null;
      stream?.getTracks().forEach(t => t.stop());
      await ctx?.close();
      if (e.name === 'NotAllowedError') throw Error('请在浏览器网站设置中允许麦克风权限');
      if (e.name === 'NotFoundError') throw Error('未找到麦克风，请检查输入设备');
      throw e;
    }
  }
  function finish(m, error) {
    if (error) m.error = error;
    if (m.stopping) return m.stopping;
    m.stopping = (async () => {
      await new Promise(resolve => {
        const timer = setTimeout(resolve, 800);
        m.flushed = () => { clearTimeout(timer); resolve(); };
        m.node.port.postMessage('stop');
      });
      m.node.port.close();
      m.stream.getTracks().forEach(t => t.stop());
      if (m.ctx.state !== 'closed') await m.ctx.close();
      if (m.used) saveBlock(m);
      await m.writes;
      m.ms = m.info.ms;
      m.state = 'idle';
      m.level = 0;
      return status();
    })();
    return m.stopping;
  }

  async function call(method, args = {}) {
    switch (method) {
      case 'hasShare': return !!shared;
      case 'discardShare': shared = null; return;
      case 'pick':
      case 'importShare': {
        const file = method === 'pick' ? await pick() : shared;
        if (method === 'importShare') shared = null;
        return file ? importBlob(args.dir, file, args.encrypted) : null;
      }
      case 'importStatus': return importing || {};
      case 'cancelImport': if (importing) importing.cancelled = true; return;
      case 'read': return read(args);
      case 'recover': return (await db().getInfo(args.dir))?.ms || 0;
      case 'start': return start(args);
      case 'status': return status();
      case 'stop': return mic ? finish(mic) : status();
      case 'ack': if (mic?.state === 'idle') mic = null; return;
      case 'pause':
        if (mic?.state === 'recording') {
          await mic.ctx.suspend();
          mic.state = 'paused';
          mic.level = 0;
        }
        return;
      case 'resume':
        if (mic?.state === 'paused') {
          await mic.ctx.resume();
          mic.state = 'recording';
        }
        return;
      case 'play': return play(args);
      case 'position': return position();
      case 'pausePlayer':
      case 'stopPlayer': return stopPlayer();
      case 'volume':
        volume = Math.max(0, Math.min(1, args.volume ?? args.value ?? 1));
        if (gain) gain.gain.value = volume;
        return;
      default: throw Error('此浏览器不支持该音频操作');
    }
  }
  globalThis.vmAudio = {call, importBlob, remove};
})();
