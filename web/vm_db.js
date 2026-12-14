// Browser persistence bridge. Meeting conversion and validation stay in Dart.
(() => {
  'use strict';
  const dbName = 'VoiceMinutes-flutter';
  const encoder = new TextEncoder();
  const decoder = new TextDecoder('utf-8', {fatal:true});
  const partSize = 2 * 1024 * 1024;
  const stores = ['meta', 'vault', 'audio'];
  let db, key, revision;
  const idOf = dir => {
    const id = dir.split('/').pop();
    if (!/^[a-zA-Z0-9_-]{1,128}$/.test(id)) throw Error('会议编号无效');
    return id;
  };
  function read(database, table, id) {
    return new Promise((resolve, reject) => {
      const req = database.transaction(table).objectStore(table).get(id);
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => reject(req.error);
    });
  }
  function commit(tables, action) {
    return new Promise((resolve, reject) => {
      const tx = db.transaction(tables, 'readwrite');
      tx.oncomplete = () => resolve();
      tx.onabort = () => reject(tx.error || Error('会议库已在其他页面修改，请刷新页面'));
      try { action(tx); } catch (err) { tx.abort(); reject(err); }
    });
  }
  function connect(name, legacy = false) {
    return new Promise((resolve, reject) => {
      const req = legacy ? indexedDB.open(name) : indexedDB.open(name, 1);
      let absent = false;
      req.onupgradeneeded = event => {
        if (legacy) {
          // Abort creation when no previous Web client has ever run.
          absent = true;
          req.transaction.abort();
        } else if (event.oldVersion === 0) {
          for (const store of stores) req.result.createObjectStore(store);
        }
      };
      req.onblocked = () => reject(Error('请关闭其他声笺标签页后重试'));
      req.onsuccess = () => {
        req.result.onversionchange = () => req.result.close();
        resolve(req.result);
      };
      req.onerror = () => absent ? resolve(null) : reject(req.error);
    });
  }
  async function init() {
    if (!globalThis.crypto?.subtle) throw Error('打开会议库需要 HTTPS 或 localhost');
    db = await connect(dbName);
    key = await read(db, 'meta', 'key');
    if (!key) {
      const fresh = await crypto.subtle.generateKey({name:'AES-GCM',length:256}, false, ['encrypt','decrypt']);
      await commit(stores, tx => {
        const meta = tx.objectStore('meta');
        const k = meta.get('key');
        k.onsuccess = () => {
          if (k.result) return;
          // Never replace a lost key in an existing database.
          for (const table of stores) {
            const count = tx.objectStore(table).count();
            count.onsuccess = () => { if (count.result) tx.abort(); };
          }
          meta.add(fresh, 'key');
          meta.add(0, 'revision');
        };
      });
      key = await read(db, 'meta', 'key');
    }
    if (!key || key.extractable) throw Error('无法取得浏览器加密密钥，请勿清理站点数据');
    await cleanupInterrupted();
  }
  let opening;
  const open = () => opening ??= init();
  // Recovery may finalize a recording or resume a billable task. A revision
  // check alone is too late if another tab is still writing audio chunks.
  // Hold one library session until the document is destroyed, even while the
  // microphone is paused. Refresh and crashes release Web Locks automatically.
  let session;
  function openLibrary() {
    return session ??= new Promise((resolve, reject) => {
      if (!navigator.locks) return reject(Error('请使用支持 Web Locks 的浏览器'));
      // Chromium can finish navigation before the previous renderer releases
      // its lock. Queue briefly for it, but never steal another tab's lock.
      const wait = new AbortController();
      const timeout = setTimeout(() => wait.abort(), 2000);
      navigator.locks.request('VoiceMinutes-library', {signal:wait.signal}, async () => {
        clearTimeout(timeout);
        await open();
        resolve();
        await new Promise(() => {});
      }).catch(error => {
        clearTimeout(timeout);
        reject(wait.signal.aborted ? Error('请关闭其他声笺页面后再试') : error);
      });
    });
  }
  async function seal(path, bytes) {
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const body = await crypto.subtle.encrypt({name:'AES-GCM', iv, additionalData:encoder.encode(path)}, key, bytes);
    return {iv,body};
  }
  async function unseal(path, record) {
    const {iv,body} = record;
    return new Uint8Array(await crypto.subtle.decrypt({name:'AES-GCM', iv, additionalData:encoder.encode(path)}, key, body));
  }
  async function readAll() {
    await open();
    const snapshot = await new Promise((resolve,reject) => {
      const tx = db.transaction(['meta','vault']);
      const rev = tx.objectStore('meta').get('revision');
      const ids = tx.objectStore('vault').getAllKeys();
      const values = tx.objectStore('vault').getAll();
      tx.oncomplete = () => resolve({rev:rev.result,ids:ids.result,values:values.result});
      tx.onabort = () => reject(tx.error);
    });
    if (!Number.isSafeInteger(snapshot.rev)) throw Error('会议库版本无效');
    const rows = Object.create(null);
    for (const [i,id] of snapshot.ids.entries()) {
      rows[id] = decoder.decode(await unseal('vault/'+id, snapshot.values[i]));
    }
    revision = snapshot.rev;
    return JSON.stringify(rows);
  }
  async function replace(payload) {
    const {changes,deleted,migrated} = JSON.parse(payload);
    const writes = [];
    for (const [id,raw] of Object.entries(changes)) {
      writes.push([id,await seal('vault/'+id,encoder.encode(raw))]);
    }
    const expected = revision;
    await commit(stores, tx => {
      const meta = tx.objectStore('meta');
      const check = meta.get('revision');
      check.onsuccess = () => {
        if (check.result !== expected) { tx.abort(); return; }
        const vault = tx.objectStore('vault');
        for (const id of deleted) {
          vault.delete(id);
          tx.objectStore('audio').delete(range(id));
        }
        for (const [id,box] of writes) {
          vault.put(box,id);
          meta.delete('stage/'+id);
        }
        if (migrated) meta.put(true,'migrated');
        meta.put(expected+1,'revision');
      };
    });
    revision = expected+1;
    for (const [id] of writes) release(id);
  }
  const address = (dir,slot) => idOf(dir)+'/'+slot;
  async function writePart(dir, slot, bytes, encrypted = true) {
    const path = address(dir,slot);
    const record = encrypted ? await seal(path,bytes) : bytes;
    await commit(['audio'], tx => tx.objectStore('audio').put(record,path));
  }
  async function part(dir,slot) {
    const path = address(dir,slot);
    const record = await read(db,'audio',path);
    if (!record) return null;
    if (record instanceof Uint8Array) {
      // Only audio explicitly saved in clear mode can be read without a MAC.
      // A replacement plaintext block must not bypass GCM verification.
      if ((!slot.startsWith('pcm/') && !slot.startsWith('raw/')) ||
          (await getInfo(dir))?.encrypted !== false) throw Error('音频目录校验失败');
      return record;
    }
    return unseal(path,record);
  }
  const putJson = (dir,slot,object) => writePart(dir,slot,encoder.encode(JSON.stringify(object)));
  async function getJson(dir,slot) {
    const bytes = await part(dir,slot);
    return bytes ? JSON.parse(decoder.decode(bytes)) : null;
  }
  const setInfo = (dir,value) => putJson(dir,'info',value);
  const getInfo = dir => getJson(dir,'info');
  const originalInfo = dir => getJson(dir,'source');
  async function putOriginal(dir,blob,encrypted = true,check) {
    let count = 0;
    for (let from = 0; from < blob.size; from += partSize) {
      check?.();
      const bytes = new Uint8Array(await blob.slice(from,from+partSize).arrayBuffer());
      await writePart(dir,'raw/'+count++,bytes,encrypted);
    }
    await putJson(dir,'source',{size:blob.size,type:blob.type,count});
  }
  async function* originalParts(dir) {
    const info = await originalInfo(dir);
    if (!info) return;
    let remaining = info.size;
    for (let i=0;i<info.count;i++) {
      const bytes = await part(dir,'raw/'+i);
      if (!bytes || bytes.length !== Math.min(partSize,remaining)) throw Error('原始音频不完整');
      remaining -= bytes.length;
      yield bytes;
    }
    if (remaining !== 0) throw Error('原始音频长度不符');
  }
  async function getOriginal(dir) {
    const info = await originalInfo(dir);
    if (!info) return null;
    const blobs = [];
    for await (const bytes of originalParts(dir)) blobs.push(new Blob([bytes]));
    return new Blob(blobs,{type:info.type});
  }
  const range = dir => IDBKeyRange.bound(address(dir,''),address(dir,'\uffff'));
  async function exists(dir) {
    await open();
    return new Promise((resolve,reject) => {
      const req = db.transaction('audio').objectStore('audio').getKey(range(dir));
      req.onsuccess = () => resolve(req.result !== undefined);
      req.onerror = () => reject(req.error);
    });
  }
  // Never reap a live tab's uncommitted restore/import. A browser crash
  // releases Web Locks. Only marked staging ids without a vault row qualify.
  // On older browsers without Web Locks we retain orphaned chunks.
  const locks = new Map();
  const lockName = id => 'VoiceMinutes-stage/'+id;
  function release(id) {
    locks.get(id)?.();
    locks.delete(id);
  }
  async function cleanupInterrupted() {
    if (!navigator.locks) return;
    const pending = await new Promise((resolve,reject) => {
      const req = db.transaction('meta').objectStore('meta').getAllKeys(range('stage'));
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => reject(req.error);
    });
    for (const path of pending) {
      const id = idOf(path);
      await navigator.locks.request(lockName(id),{ifAvailable:true},async lock => {
        if (!lock) return;
        await commit(stores,tx => {
          const meta = tx.objectStore('meta');
          const staged = meta.get(path);
          const row = tx.objectStore('vault').getKey(id);
          row.onsuccess = () => {
            if (staged.result && row.result === undefined) tx.objectStore('audio').delete(range(id));
            meta.delete(path);
          };
        });
      });
    }
  }
  async function reserve(dir) {
    await open();
    const id = idOf(dir);
    if (navigator.locks) {
      const acquired = await new Promise((resolve,reject) => {
        navigator.locks.request(lockName(id),{ifAvailable:true},lock => {
          if (!lock) return resolve(false);
          return new Promise(done => {
            locks.set(id,done);
            resolve(true);
          });
        }).catch(reject);
      });
      if (!acquired) return false;
    }
    let saved = false;
    try {
      saved = await beginStaging(id);
      return saved;
    } finally {
      if (!saved) release(id);
    }
  }
  async function beginStaging(dir) {
    let reserved = false;
    await commit(stores, tx => {
      const audio = tx.objectStore('audio');
      const row = tx.objectStore('vault').getKey(dir);
      const req = audio.getKey(range(dir));
      req.onsuccess = () => {
        if (req.result !== undefined || row.result !== undefined) return;
        tx.objectStore('meta').put(true,'stage/'+dir);
        audio.add(true,address(dir,'reserved'));
        reserved = true;
      };
    });
    return reserved;
  }
  async function remove(dir) {
    await open();
    const id = idOf(dir);
    try {
      await commit(['audio','meta'],tx => {
        tx.objectStore('audio').delete(range(id));
        tx.objectStore('meta').delete('stage/'+id);
      });
    } finally { release(id); }
  }
  // Only a new site, never an empty migrated library, gets starter meetings.
  async function legacyRows(withOrigin = false) {
    const payload = (items, fresh) => JSON.stringify(withOrigin ? {items, fresh} : items);
    if (await read(db,'meta','migrated')) return null;
    const old = await connect('VoiceMinutes-web',true);
    try {
      const items = old ? await read(old,'library','items') : undefined;
      if (items !== undefined) return payload(items, false);
      if (old || revision > 0) return payload([], false);
      const response = await fetch('demo/samples.json');
      if (!response.ok) throw Error('无法载入会议示例');
      return payload(await response.json(), true);
    } finally { old?.close(); }
  }
  // Restored recordings have no original, new imports lack a legacy/lazy
  // marker. Authenticate the encrypted MP3 and compare every byte by SHA-256.
  async function matchesSample(id, digest) {
    try {
      if (!/^demo[0-4]$/.test(id)) return false;
      const info = await getInfo(id);
      if (info?.encrypted !== true || info.original !== true ||
          (info.lazy !== true && info.legacy !== true) ||
          info.name !== id+'.mp3') return false;
      const src = await originalInfo(id);
      if (!src || src.count !== 1 || src.size > partSize) return false;
      const file = await getOriginal(id);
      const hash = await crypto.subtle.digest('SHA-256', await file.arrayBuffer());
      return Array.from(new Uint8Array(hash), b => b.toString(16).padStart(2,'0')).join('') === digest;
    } catch { return false; }
  }
  async function migrateAudio(id,name,ms,sample) {
    idOf(id);
    let blob;
    if (sample) {
      if (!/^demo[0-4]$/.test(id)) throw Error('无效示例编号');
      const response = await fetch('demo/'+id+'.mp3');
      if (!response.ok || !response.headers.get('content-type')?.startsWith('audio/')) throw Error('无法加载示例录音');
      blob = await response.blob();
    } else {
      const old = await connect('VoiceMinutes-web',true);
      try { blob = old && await read(old,'audio',id); } finally { old?.close(); }
    }
    if (!(blob instanceof Blob) || !blob.size) return false;
    // Do not decode, downsample or transcode during an upgrade. Verify every
    // original byte before committing the corresponding meeting to the vault.
    await putOriginal(id,blob,true);
    let offset = 0;
    for await (const bytes of originalParts(id)) {
      const source = new Uint8Array(await blob.slice(offset,offset+bytes.length).arrayBuffer());
      if (bytes.some((byte,i) => byte !== source[i])) throw Error('旧录音校验失败');
      offset += bytes.length;
    }
    if (offset !== blob.size) throw Error('旧录音长度校验失败');
    await setInfo(id,{name,ms,encrypted:true,lazy:true,original:true});
    return true;
  }
  async function putChunk(dir,index,bytes,encrypted) {
    if (index === 0 && dir.includes('/.importing/') && !(await reserve(dir))) {
      throw Error('导入任务冲突，请重新选择文件');
    }
    return writePart(dir,'pcm/'+index,bytes,encrypted);
  }
  globalThis.vmDB = Object.freeze({
    open,openLibrary,readAll,replace,legacyRows,migrateAudio,matchesSample,
    putChunk,
    getChunk:(dir,index) => part(dir,'pcm/'+index),
    setInfo,getInfo,putOriginal,getOriginal,originalParts,originalInfo,
    remove,exists,reserve,cleanup:open
  });
})();
