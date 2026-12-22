"""Prepare the pinned VoxWeave dependency after flutter pub get."""

import argparse
import json
import subprocess
import sys
from pathlib import Path
from urllib.parse import urljoin, urlparse
from urllib.request import url2pathname

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--ios", action="store_true", help="Also prepare the Apple XCFramework")
args = parser.parse_args()
config = root / ".dart_tool/package_config.json"
packages = json.loads(config.read_text())["packages"]
package = next(item for item in packages if item["name"] == "offline_asr_module")
uri = urlparse(urljoin(config.as_uri(), package["rootUri"]))
tools = Path(url2pathname(uri.path)) / "tool"
subprocess.run(
    [sys.executable, tools / "prepare_models.py", "--mobile-assets", root / "assets/models"],
    check=True,
)
if args.ios:
    subprocess.run([sys.executable, tools / "prepare_apple_ort.py"], check=True)
