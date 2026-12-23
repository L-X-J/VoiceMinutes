"""Check pinned VoxWeave metadata. Only simulator probes need model binaries."""

import argparse
import hashlib
import json
import runpy
import shutil
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.parse import urljoin, urlparse
from urllib.request import url2pathname

root = Path(__file__).resolve().parents[1]
assets = root / "assets/offline_asr"
manifest = json.loads((assets / "manifest.json").read_text())
config = root / ".dart_tool/package_config.json"
packages = json.loads(config.read_text())["packages"]
package = next(item for item in packages if item["name"] == "offline_asr_module")
uri = urlparse(urljoin(config.as_uri(), package["rootUri"]))
tools = Path(url2pathname(uri.path)) / "tool"


def check_manifest():
    # Collect the pinned release definitions without calling their downloaders.
    module = runpy.run_path(str(tools / "prepare_models.py"))
    packages = []
    notices = []

    def collect(category, release, size, digest, files):
        packages.append({
            "id": "x-asr" if release == module["X_ASR_RELEASE"] else "nemotron",
            "bytes": size,
            "sha256": digest,
            "primary": f"https://file.voiceminutes.icxl.net/models/v1/{release}.tar.bz2",
            "fallback": f"{module['RELEASES']}/{category}/{release}.tar.bz2",
            "entries": [
                {"path": f"{release}/{original}", "name": name, "bytes": length, "sha256": checksum}
                for name, original, length, checksum in files
            ],
        })

    for name in ("prepare_x_asr", "prepare_nemotron"):
        prepare = module[name]
        prepare.__globals__.update(prepare_archive_models=collect, bundle_notices=notices.append)
        prepare()
    if packages != manifest["files"]:
        raise ValueError("Offline ASR manifest differs from the pinned VoxWeave release")
    for prefix in notices:
        for suffix in ("NOTICE", "LICENSE"):
            name = f"{prefix}.{suffix}"
            if (assets / name).read_bytes() != (tools / "model_notices" / name).read_bytes():
                raise ValueError(f"Missing or modified model notice: {name}")


def matches(file, spec):
    if not file.is_file() or file.stat().st_size != spec["bytes"]:
        return False
    digest = hashlib.sha256()
    with file.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest() == spec["sha256"]


def stage(directory):
    directory = directory.resolve() / manifest["version"]
    if assets.parent in directory.parents:
        raise ValueError("Model archives must stay outside Flutter assets")
    directory.mkdir(parents=True, exist_ok=True)
    for spec in manifest["files"]:
        target = directory / (spec["id"] + ".tar.bz2")
        if not matches(target, spec):
            with TemporaryDirectory(dir=directory) as scratch:
                path = Path(scratch) / target.name
                for source in ("primary", "fallback"):
                    result = subprocess.run([
                        "curl", "-q", "-fsSL", "--retry", "1", "--connect-timeout", "15",
                        "--max-time", "600", "--max-filesize", str(spec["bytes"]),
                        "--proto", "=https", "--proto-redir", "=https",
                        "-o", str(path), spec[source],
                    ])
                    if result.returncode == 0 and matches(path, spec):
                        break
                    print(f"{source} failed verification for {target.name}", file=sys.stderr)
                else:
                    raise ValueError(f"No valid archive for {target.name}")
                path.replace(target)
    for notice in assets.iterdir():
        if notice.suffix in (".LICENSE", ".NOTICE"):
            shutil.copyfile(notice, directory / notice.name)
    print(f"Verified offline model archives in {directory}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ios", action="store_true", help="Prepare the Apple ONNX XCFramework")
    parser.add_argument("--stage", type=Path, help="Stage verified archives and notices for simulator tests")
    args = parser.parse_args()
    check_manifest()
    if args.ios:
        subprocess.run([sys.executable, tools / "prepare_apple_ort.py"], check=True)
    if args.stage:
        stage(args.stage)
