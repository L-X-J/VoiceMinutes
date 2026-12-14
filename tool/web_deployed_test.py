"""Check production UI and legacy data in disposable profiles with mocked AI."""
import os
from playwright.sync_api import sync_playwright
from web_storage_test import run_app
from web_app_test import exercise
from web_markdown_test import exercise as exercise_markdown


def main():
    origin = "https://voiceminutes.icxl.net"
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=os.environ["BROWSER"],
                                     args=["--use-fake-device-for-media-stream", "--use-fake-ui-for-media-stream"])
        print(browser.version, flush=True)
        run_app(origin, browser)
        page = browser.new_page(viewport={"width": 1440, "height": 960}, locale="zh-CN", service_workers="block",
                                permissions=["microphone"])
        exercise(page, origin, None)
        doc = browser.new_page(viewport={"width": 1440, "height": 900}, locale="zh-CN", service_workers="block")
        exercise_markdown(doc, origin, None)
        browser.close()


if __name__ == "__main__":
    main()
