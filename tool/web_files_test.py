"""Exercise the Web file bridge with real downloads, IndexedDB and Web Crypto.
Requires Python Playwright and Chromium, or BROWSER pointing to Chrome/Edge.
"""
import hashlib
import os
import shutil
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread

from playwright.sync_api import sync_playwright


def open_page(browser, origin):
    page = browser.new_page(accept_downloads=True)
    page.goto(origin + "/vm_files.js")
    for source in ("vm_db", "vm_audio", "vm_files"):
        page.add_script_tag(url=f"{origin}/{source}.js")
    page.evaluate("() => vmDB.readAll()")
    return page


def run(browser, origin, directory):
    # A built-in synthetic sample exercises migration and lazy decoding.
    page = open_page(browser, origin)
    assert page.evaluate("() => vmDB.migrateAudio('demo0','demo0.mp3',141520,true)")
    digest = hashlib.sha256((web / "demo/demo0.mp3").read_bytes()).hexdigest()
    assert page.evaluate("hash=>vmDB.matchesSample('demo0',hash)", digest)
    with page.expect_download() as pending:
        page.evaluate("() => vmFiles.document(new TextEncoder().encode('录音'), '记录.txt', 'text/plain', false)")
    assert pending.value.path().read_text() == "录音"
    assert pending.value.suggested_filename == "记录.txt"
    # Browser tests use the ordinary <a download> path and a real file input.
    with page.expect_download() as pending:
        page.evaluate("""async () => {
          while (navigator.userActivation?.isActive) await new Promise(r => setTimeout(r, 100))
          await vmFiles.audio('demo0','原件')
        }""")
    assert pending.value.path().read_bytes() == (web / "demo/demo0.mp3").read_bytes()
    password = os.urandom(16).hex()
    with page.expect_download(timeout=60000) as pending:
        page.evaluate("""async password => {
          while (navigator.userActivation?.isActive) await new Promise(r => setTimeout(r, 100))
          await vmFiles.call('backup',{
            password, dirs:{demo0:'audio/demo0'},
            metadata:JSON.stringify({version:1,meetings:[{id:'demo0',ms:141520,title:'测试'}]})
          })
        }""", password)
    backup = directory / "test.vmb"
    pending.value.save_as(backup)
    assert backup.read_bytes()[:4] == b'VMB\1'
    sample = "() => vmAudio.call('read',{dir:'demo0',start:1999,end:2001}).then(a=>Array.from(a))"
    expected = page.evaluate(sample)
    page.close()

    other = open_page(browser, origin)
    with other.expect_file_chooser() as selected:
        other.evaluate("""password => {
          window.restoring = vmFiles.call('restore', {password, root:'audio/restore_tmp'})
        }""", password)
    selected.value.set_files(backup)
    restored = other.evaluate("async () => JSON.parse(await restoring)")
    assert restored['meetings'][0]['audioEncrypted']
    other.evaluate("""async () => {
      const meeting = JSON.parse(await restoring).meetings[0]
      await vmDB.replace(JSON.stringify({ changes:{demo0:JSON.stringify(meeting)}, deleted:[] }))
      await vmFiles.call('finishRestore',{commit:true})
    }""")
    # Backup restoration produces user-owned PCM with the very same ID.
    # It must never inherit eligibility for batch demo deletion.
    assert not other.evaluate("hash=>vmDB.matchesSample('demo0',hash)", digest)
    assert other.evaluate(sample) == expected
    assert other.evaluate("async () => (await vmDB.getInfo('demo0')).ms") == 141520
    other.close()


if __name__ == "__main__":
    web = Path(__file__).resolve().parents[1] / "web"
    handler = partial(SimpleHTTPRequestHandler, directory=str(web))
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server, sync_playwright() as pw:
        Thread(target=server.serve_forever, daemon=True).start()
        browser = pw.chromium.launch(executable_path=os.getenv("BROWSER") or shutil.which("chromium"))
        with TemporaryDirectory() as folder:
            run(browser, f"http://127.0.0.1:{server.server_port}", Path(folder))
        print(f"Web file bridge passed on {browser.version}")
        browser.close()
        server.shutdown()
