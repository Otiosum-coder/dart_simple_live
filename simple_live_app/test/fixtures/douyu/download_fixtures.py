"""Refresh the nine rendering fixtures from exact URLs in the bundled catalog.
Run manually from the repository root; Flutter tests never run this downloader.
"""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import re
from pathlib import Path
import urllib.request

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
SOURCE = ROOT / "simple_live_core/lib/src/danmaku/douyu_global_emoticons.g.dart"
NAMES = {
    "鱼丸闭嘴": "closed-mouth.png",
    "鲨鱼VIP": "vip.png",
    "鲨鱼指责": "accuse.png",
    "鲨鱼打扰了": "excuse-me.png",
    "鲨鱼土块": "earth.png",
    "鲨鱼投币": "coin.png",
    "鲨鱼毒奶": "jinx.png",
    "鲨鱼财神": "wealth.png",
    "鲨鱼狗骨头": "dog-bone.png",
}
source = SOURCE.read_text(encoding="utf-8")
catalog_text = source[source.index("{"):source.rindex("}") + 1]
catalog = json.loads(re.sub(r",(\s*[}\]])", r"\1", catalog_text))
entries = {key: value for pack in catalog["emotion"] for key, value in pack["em"].items()}


def download(item):
    alias, filename = item
    url = entries[alias]["img_url"]
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=30) as response:
        payload = response.read()
    if not payload.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError(f"Expected official PNG for {alias}")
    (HERE / filename).write_bytes(payload)
    print(f"{filename}: {len(payload)} bytes; sha256={hashlib.sha256(payload).hexdigest()}")


with ThreadPoolExecutor(max_workers=5) as pool:
    list(pool.map(download, NAMES.items()))
