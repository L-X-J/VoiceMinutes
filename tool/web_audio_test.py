"""End-to-end Web audio bridge tests with encrypted IndexedDB and real Workers.

Run pip install playwright psutil, set BROWSER to Chrome/Edge, and pass
--long to include 5, 30, 60 and 120 minute imports. Nothing leaves localhost.
"""

import argparse
import json
import math
import os
import shutil
import struct
import subprocess
import tempfile
import wave
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Event, Thread
from time import monotonic

import psutil
from playwright.sync_api import sync_playwright

WEB = Path(__file__).resolve().parents[1] / "web"
EXE = os.getenv("BROWSER") or shutil.which("chromium")
CSP = next(
    line.strip().split(": ", 1)[1]
    for line in (WEB / "_headers").read_text().splitlines()
    if "Content-Security-Policy:" in line
)


class Assets(SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Content-Security-Policy", CSP)
        super().end_headers()

    def log_message(self, *args):
        pass


class Memory:
    def __init__(self, browser):
        session = browser.new_browser_cdp_session()
        info = session.send("SystemInfo.getProcessInfo")["processInfo"]
        self.process = psutil.Process(next(p["id"] for p in info if p["type"] == "browser"))
        self.stop = Event()
        self.baseline = self.peak = self.measure()

    def measure(self):
        total = 0
        for process in [self.process, *self.process.children(recursive=True)]:
            try:
                total += process.memory_full_info().pss
            except (psutil.NoSuchProcess, psutil.AccessDenied):
                continue
        return round(total / 1048576, 2)

    def sample(self):
        while not self.stop.wait(0.1):
            self.peak = max(self.peak, self.measure())

    def __enter__(self):
        self.thread = Thread(target=self.sample)
        self.thread.start()
        return self

    def __exit__(self, *args):
        self.stop.set()
        self.thread.join()


def make_audio(path, seconds):
    with wave.open(str(path), "wb") as output:
        output.setparams((1, 2, 16000, seconds * 16000, "NONE", ""))
        for second in range(seconds):
            # Distinct frequencies expose accidental chunk reordering.
            output.writeframesraw(tones[second % len(tones)])


tones = [
    b"".join(struct.pack("<h", round(8000 * math.sin(math.tau * hz * i / 16000)))
             for i in range(16000))
    for hz in (440, 540, 650, 730, 810, 960, 1200)
]


def load(page, root):
    page.goto(root + "/vm_audio.js")
    for script in ("vm_db.js", "vm_audio.js"):
        page.add_script_tag(url=root + "/" + script)
    page.evaluate("() => vmDB.open()")


def imported(page, root, file, seconds, browser):
    load(page, root)
    with page.expect_file_chooser() as pick:
        page.evaluate("""() => {
          window.result = vmAudio.call('pick', {dir:'new', encrypted:true});
        }""")
    duration = seconds * 1000
    with Memory(browser) as memory:
        before = monotonic()
        pick.value.set_files(str(file))
        info = page.evaluate("() => window.result")
        elapsed = monotonic() - before
        assert info["count"] == seconds // 5 and info["ms"] == duration, info
        load(page, root)
        assert page.evaluate("() => vmAudio.call('recover',{dir:'new'})") == duration
        assert page.evaluate("async () => (await vmDB.originalInfo('new')).size") == file.stat().st_size
        # Exercise the same authenticated reads used for transcription. Check
        # every byte, spanning chunk boundaries, without a full-track buffer.
        before = monotonic()
        page.evaluate("""async duration => {
          const tones = [440,540,650,730,810,960,1200].map(hz =>
            Int16Array.from({length:16000}, (_,i) =>
              Math.round(8000*Math.sin(2*Math.PI*hz*i/16000))));
          for (let start=0; start<duration; start+=29999) {
            const end = Math.min(start+29999,duration);
            const bytes = await vmAudio.call('read',{dir:'new',start,end});
            if (bytes.length !== (end-start)*32) throw Error('missing data');
            const samples = new Int16Array(bytes.buffer);
            for (let i=0; i<samples.length; i++) {
              const n = i+start*16;
              if (samples[i] !== tones[Math.floor(n/16000)%tones.length][n%16000])
                throw Error('mismatch at '+n);
            }
          }
        }""", duration)
        checked = monotonic() - before
    print(json.dumps(dict(
        version=browser.version, seconds=seconds, bytes=file.stat().st_size,
        import_s=round(elapsed, 3), verify_s=round(checked, 3),
        baseline_MiB=memory.baseline, peak_MiB=memory.peak,
    )), flush=True)


def formats(page, directory):
    for extension in ("wav", "m4a", "mp3", "ogg", "webm", "flac"):
        path = Path(directory) / ("stereo." + extension)
        subprocess.run([
            "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-f", "lavfi",
            "-i", "sine=frequency=800:sample_rate=48000:duration=12", "-ac", "2", str(path),
        ], check=True)
        with page.expect_file_chooser() as pick:
            page.evaluate("ext=>{window.p=vmAudio.call('pick',{dir:ext,encrypted:true})}", extension)
        pick.value.set_files(str(path))
        info = page.evaluate("()=>window.p")
        crossings = page.evaluate("""async dir=>{
            const pcm = new Int16Array((await vmAudio.call("read",{dir,start:1000,end:11000})).buffer);
            return pcm.reduce((n,x,i)=> i && x>=0 && pcm[i-1]<0 ? n+1:n,0);
        }""", extension)
        print(extension, info["ms"], crossings)
        assert abs(info["ms"]-12000) < 100 and abs(crossings-8000) <= 1


def import_edges(page):
    page.evaluate("""async () => {
      // Simulate a browser drop with a synthetic MP3 from the app bundle.
      const blob = await (await fetch('demo/demo1.mp3')).blob();
      const transfer = new DataTransfer();
      transfer.items.add(new File([blob], 'drop.mp3', {type:'audio/mpeg'}));
      let event = false;
      addEventListener('vm-drop', () => { event = true; }, {once:true});
      dispatchEvent(new DragEvent('drop', {dataTransfer:transfer}));
      if (!event || !(await vmAudio.call('hasShare'))) throw Error('drop not received');
      const dir = 'browser/.importing/drop';
      const imported = await vmAudio.call('importShare', {dir, encrypted:true});
      if (imported.name !== 'drop.mp3' || !imported.ms) throw Error('drop failed');
      if (await vmAudio.call('hasShare')) throw Error('duplicate share');
      await vmDB.remove(dir);
      const pending = vmAudio.importBlob(dir,blob,true);
      await vmAudio.call('cancelImport');
      if ((await pending) || await vmDB.getInfo(dir)) throw Error('cancel failed');
      const invalid = await vmAudio.importBlob(dir,new Blob(['invalid']),true)
        .then(() => false, () => true);
      if (!invalid || await vmDB.getInfo(dir)) throw Error('malformed audio accepted');
    }""")
    print("Drop, cancellation and malformed input passed.", flush=True)


def denied_microphone(browser, root):
    # An empty permission allowlist explicitly denies microphone access in
    # this separate profile. No navigator API is replaced by a test stub.
    context = browser.new_context()
    context.grant_permissions([], origin=root)
    page = context.new_page()
    load(page, root)
    assert page.evaluate("""async () => {
      if ((await navigator.permissions.query({name:'microphone'})).state !== 'denied') return false;
      try { await vmAudio.call('start', {dir:'denied'}); return false; }
      catch {
        return (await vmAudio.call('status')).state === 'idle' && !(await vmDB.getInfo('denied'));
      }
    }""")
    context.close()
    print("Denied microphone left no capture or audio record.", flush=True)


def playback_and_record(page, root):
    # Hold the first real encrypted chunk write while deleting its meeting.
    page.evaluate("""async () => {
      const db = window.vmDB;
      await db.migrateAudio('demo1','demo1.mp3',0,true);
      let ready, resume;
      const writing = new Promise(r => ready = r);
      const hold = new Promise(r => resume = r);
      window.vmDB = {...db, async putChunk(...args) {
        ready();
        await hold;
        return db.putChunk(...args);
      }};
      try {
        const read = vmAudio.call('read',{dir:'demo1',start:0,end:1}).then(() => true, () => false);
        await Promise.race([writing, read.then(() => { throw Error('no write'); })]);
        const removal = vmAudio.remove('audio/demo1');
        resume();
        await removal;
        if (await read || await db.getChunk('demo1',0) || await db.getInfo('demo1'))
          throw Error('deleted audio reappeared');
      } finally { window.vmDB = db; resume(); }
    }""")
    print("Deletion during lazy decode left no orphan audio.", flush=True)
    page.evaluate("() => vmDB.migrateAudio('demo0','demo0.mp3',141520,true)")
    page.evaluate("() => vmAudio.call('play',{dir:'demo0',ms:41000,speed:1.5})")
    page.wait_for_timeout(500)
    pos = page.evaluate("() => vmAudio.call('position')")
    assert pos["playing"] and pos["ms"] > 41500, pos
    page.evaluate("() => vmAudio.call('pausePlayer')")
    assert not page.evaluate("async () => (await vmAudio.call('position')).playing")
    page.evaluate("() => vmAudio.call('start',{dir:'mic'})")
    deadline = monotonic() + 30
    while page.evaluate("async () => (await vmAudio.call('status')).ms") < 5400:
        assert monotonic() < deadline, "No virtual microphone input"
        page.wait_for_timeout(100)
    page.evaluate("() => vmAudio.call('pause')")
    page.wait_for_timeout(200)
    paused = page.evaluate("() => vmAudio.call('status')")
    assert paused["state"] == "paused"
    page.wait_for_timeout(200)
    assert paused["ms"] == page.evaluate("async () => (await vmAudio.call('status')).ms")
    page.evaluate("() => vmAudio.call('resume')")
    page.wait_for_timeout(500)
    stopped = page.evaluate("() => vmAudio.call('stop')")
    assert stopped["state"] == "idle" and stopped["ms"] > paused["ms"]
    page.evaluate("() => vmAudio.call('ack')")
    load(page, root)
    assert page.evaluate("() => vmAudio.call('recover',{dir:'mic'})") == stopped["ms"]
    page.evaluate("""async () => {
       const pcm = await vmAudio.call('read',{dir:'mic',start:0,end:5500});
       if (!pcm.some(x=>x)) throw Error('no signal');
    }""")
    # Simulate abrupt navigation. Only fully committed blocks are durable.
    page.evaluate("() => vmAudio.call('start',{dir:'interrupted'})")
    deadline = monotonic() + 30
    while page.evaluate("() => vmAudio.call('recover',{dir:'interrupted'})") < 5000:
        assert monotonic() < deadline, "No durable microphone chunk"
        page.wait_for_timeout(150)
    load(page, root)
    assert page.evaluate("() => vmAudio.call('recover',{dir:'interrupted'})") >= 5000
    print("MP3 lazy decode, seek, pause, virtual mic, recovery after reload passed.", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--long", action="store_true")
    parser.add_argument("--formats", action="store_true", help="Also test six stereo codecs via ffmpeg")
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", 0), partial(Assets, directory=WEB)) as srv:
        root = "http://127.0.0.1:" + str(srv.server_port)
        Thread(target=srv.serve_forever, daemon=True).start()
        with tempfile.TemporaryDirectory() as td, sync_playwright() as pw:
            file = Path(td) / "synthetic.wav"
            for seconds in ([30, 300, 1800, 3600, 7200] if args.long else [30]):
                make_audio(file, seconds)
                with pw.chromium.launch(
                    executable_path=EXE, headless=True,
                    args=["--use-fake-device-for-media-stream"],
                ) as browser:
                    page = browser.new_page(permissions=["microphone"])
                    imported(page, root, file, seconds, browser)
                    if seconds == 30:
                        if args.formats:
                            formats(page, td)
                        import_edges(page)
                        denied_microphone(browser, root)
                        playback_and_record(page, root)
        srv.shutdown()
