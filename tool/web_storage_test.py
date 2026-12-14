"""Headless, same-origin IndexedDB migration and integrity tests.

Requires Python Playwright and Chromium (or set BROWSER to an executable).
All databases live in a new ephemeral browser context.
"""

import argparse
import json
import os
import shutil
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread

from playwright.sync_api import sync_playwright


class Handler(SimpleHTTPRequestHandler):
    extensions_map = {**SimpleHTTPRequestHandler.extensions_map, ".js": "text/javascript; charset=utf-8"}

    def log_message(self, *args):
        pass


def run(origin, browser):
    context = browser.new_context()

    def load(page):
        page.goto(origin + "/vm_db.js")
        page.add_script_tag(url=origin + "/vm_db.js", type="module")
        page.evaluate("() => vmDB.open()")

    page = context.new_page()
    load(page)
    assert page.evaluate("async () => JSON.parse(await vmDB.legacyRows()).length") == 5
    assert page.evaluate("async () => (await indexedDB.databases()).length") == 1
    assert page.evaluate("() => vmDB.migrateAudio('demo0','demo0.mp3',141520,true)")
    assert page.evaluate("() => vmDB.getInfo('audio/demo0')")["lazy"]
    page.evaluate("""async () => {
      const src = new Uint8Array(2*1024*1024+8).fill(23);
      src[src.length-1] = 99;
      await new Promise((resolve,reject) => {
        const req = indexedDB.open('VoiceMinutes-web',1);
        req.onupgradeneeded = () => {
          req.result.createObjectStore('library').put([{id:'abc'}],'items');
          req.result.createObjectStore('audio').put(new Blob([src]),'abc');
        };
        req.onsuccess = () => { req.result.close(); resolve(); };
        req.onerror = () => reject(req.error);
      });
    }""")
    # Inject a fault on the last chunk. This exercises transaction failure,
    # without needing to fill the user's disk or depend on the OS quota.
    assert page.evaluate("""async () => {
      const put = IDBObjectStore.prototype.put;
      try {
        IDBObjectStore.prototype.put = function(value,id) {
          if (id === 'abc/raw/1') throw new DOMException('synthetic','QuotaExceededError');
          return put.call(this,value,id);
        };
        await vmDB.migrateAudio('abc','recording.webm',3000,false);
        return false;
      } catch (err) { return err.name === 'QuotaExceededError'; }
      finally { IDBObjectStore.prototype.put = put; }
    }""")
    assert page.evaluate("() => vmDB.getInfo('abc')") is None
    assert page.evaluate("() => vmDB.legacyRows()") == '[{"id":"abc"}]'
    assert page.evaluate("() => vmDB.migrateAudio('abc','recording.webm',3000,false)")
    # Crash before migration marker. Retrying must keep the original intact.
    load(page)
    assert page.evaluate("() => vmDB.readAll()") == "{}"
    assert page.evaluate("() => vmDB.legacyRows()") == '[{"id":"abc"}]'
    assert page.evaluate("() => vmDB.migrateAudio('abc','recording.webm',3000,false)")
    assert page.evaluate("async () => (await vmDB.originalInfo('abc')).count") == 2
    assert page.evaluate("""async () => {
      const file = await vmDB.getOriginal('audio/abc');
      return new Uint8Array(await file.slice(-1).arrayBuffer())[0];
    }""") == 99
    page.evaluate("""() => vmDB.replace(JSON.stringify({
      changes:{abc:'{"title":"synthetic"}'},deleted:[],migrated:true
    }))""")
    load(page)
    assert page.evaluate("() => vmDB.legacyRows()") is None
    assert page.evaluate("async () => JSON.parse(await vmDB.readAll()).abc") == '{"title":"synthetic"}'
    assert page.evaluate("() => vmDB.reserve('backup')") is True
    assert page.evaluate("() => vmDB.reserve('backup')") is False
    assert page.evaluate("() => vmDB.reserve('abc')") is False
    other = context.new_page()
    load(other)
    assert other.evaluate("() => vmDB.exists('backup')")
    assert not other.evaluate("() => vmDB.reserve('backup')")
    other.close()
    page.evaluate("() => vmDB.remove('backup')")
    page.evaluate("() => vmDB.putChunk('audio/.importing/job',0,new Uint8Array([2]),true)")
    assert page.evaluate("() => vmDB.exists('job')")
    load(page)
    assert not page.evaluate("() => vmDB.exists('job')")
    page.evaluate("() => vmDB.readAll()")
    assert not page.evaluate("() => vmDB.exists('backup')")
    tab = context.new_page()
    load(tab)
    tab.evaluate("() => vmDB.readAll()")
    page.evaluate("""() => vmDB.replace(JSON.stringify({
      changes:{abc:'{"title":"changed"}'},deleted:[]
    }))""")
    assert tab.evaluate("""async () => {
      try { await vmDB.replace(JSON.stringify({changes:{},deleted:['abc']})); }
      catch { return true; }
      return false;
    }""")
    tab.close()
    assert page.evaluate("""async () => {
      const request = req => new Promise((resolve,reject) => {
        req.onsuccess = () => resolve(req.result);
        req.onerror = () => reject(req.error);
      });
      const old = await request(indexedDB.open('VoiceMinutes-web'));
      const blob = await request(old.transaction('audio').objectStore('audio').get('abc'));
      if (blob.size !== 2*1024*1024+8) return false;
      const db = await request(indexedDB.open('VoiceMinutes-flutter'));
      const get = (table,id) => request(db.transaction(table).objectStore(table).get(id));
      if ((await get('meta','key')).extractable) return false;
      const row = await get('vault','abc');
      if (new TextDecoder().decode(row.body).includes('changed')) return false;
      await vmDB.putChunk('abc',0,new Uint8Array([1,2,3]),true);
      const box = await get('audio','abc/pcm/0');
      if (box.body.byteLength !== 19) return false;
      await request(db.transaction('audio','readwrite').objectStore('audio').put(box,'abc/pcm/1'));
      try { await vmDB.getChunk('abc',1); return false; } catch {}
      await request(db.transaction('audio','readwrite').objectStore('audio').put(new Uint8Array([2]),'abc/pcm/0'));
      try { await vmDB.getChunk('abc',0); return false; } catch {}
      await vmDB.setInfo('plain',{encrypted:false});
      await vmDB.putChunk('plain',0,new Uint8Array([7]),false);
      if ((await vmDB.getChunk('plain',0))[0] !== 7) return false;
      await request(db.transaction('meta','readwrite').objectStore('meta').delete('key'));
      return localStorage.length === 0;
    }""")
    page.reload()
    page.add_script_tag(url=origin + "/vm_db.js", type="module")
    assert page.evaluate("async () => {try {await vmDB.open(); return false;} catch {return true;}}")
    context.close()



def run_app(origin, browser):
    """Exercise both Dart conversion and the bridge in a release build."""
    context = browser.new_context()
    page = context.new_page()
    page.goto(origin + "/vm_db.js")
    page.evaluate("""async () => {
      const blob = await (await fetch('/demo/demo0.mp3')).blob();
      const [row] = await (await fetch('/demo/samples.json')).json();
      const items = [
        {...row,sample:false,id:'test1',notes:'memo',star:true},
        {...row,sample:false,id:'test2',task:'job_123',rows:[],summary:'',decisions:[],tasks:[]}
      ];
      await new Promise((resolve,reject) => {
        const req = indexedDB.open('VoiceMinutes-web',1);
        req.onupgradeneeded = () => {
          req.result.createObjectStore('library').put(items,'items');
          const audio = req.result.createObjectStore('audio');
          for (const item of items) audio.put(blob,item.id);
        };
        req.onsuccess = () => { req.result.close(); resolve(); };
        req.onerror = () => reject(req.error);
      });
    }""")
    for _ in range(2):
        page.goto(origin + "/")
        page.wait_for_function("() => !!window.vmDB && !document.querySelector('#launch')", timeout=60000)
        data = json.loads(page.evaluate("() => vmDB.readAll()"))
        assert set(data) == {"_settings", "test1", "test2"}, data.keys()
        first, second = json.loads(data["test1"]), json.loads(data["test2"])
        assert first["favorite"] and first["notes"] == "memo"
        assert len(first["segments"]) == 14
        assert first["minutes"]["decisions"][0]["evidenceSegmentIds"] == ["t3"]
        assert second["checkpoint"]["taskId"] == "job_123"
        assert page.evaluate("async () => (await vmDB.getOriginal('test1')).size") > 0
    other = context.new_page()
    other.goto(origin + "/vm_db.js")
    other.add_script_tag(url=origin + "/vm_db.js", type="module")
    assert other.evaluate("""async () => {
      try { await vmDB.openLibrary(); return false; }
      catch (e) { return e.message.includes("其他声笺页面"); }
    }""")
    other.reload()
    other.add_script_tag(url=origin + "/vm_db.js", type="module")
    # Begin acquisition before the old renderer exits. Verify it queues
    # instead of taking over an active library or failing on quick reload.
    other.evaluate("() => { window.opening = vmDB.openLibrary(); }")
    other.wait_for_function('''async () => (await navigator.locks.query()).pending
        .some(lock => lock.name === "VoiceMinutes-library")''')
    page.close()
    other.evaluate("() => window.opening")
    assert json.loads(other.evaluate("() => vmDB.readAll()")) == data
    print("Release migration, reload and exclusive tab recovery passed")
    context.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--build", type=Path, help="also test Dart migration in build/web")
    options = parser.parse_args()
    web = options.build or Path(__file__).resolve().parents[1] / "web"
    handler = partial(Handler, directory=str(web))
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server, sync_playwright() as pw:
        Thread(target=server.serve_forever, daemon=True).start()
        browser = pw.chromium.launch(executable_path=os.getenv("BROWSER") or shutil.which("chromium"))
        run(f"http://127.0.0.1:{server.server_port}", browser)
        print(f"Web storage passed on {browser.version}")
        if options.build:
            run_app(f"http://127.0.0.1:{server.server_port}", browser)
        browser.close()
        server.shutdown()
