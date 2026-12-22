"""仅供离线回放：核对已审核的同一插件包，在空的临时目录内展开。"""
import hashlib
import io
import os
import sys
import zipfile
from pathlib import Path

archive = Path(os.environ["NOVA_NAV_PREVIEW"])
data = archive.read_bytes()
if hashlib.sha256(data).hexdigest() != os.environ["NOVA_NAV_PREVIEW_SHA256"]:
    raise SystemExit("预览插件 SHA-256 不匹配")
directory = Path(sys.argv[1]) / "letter-navigation"
directory.mkdir()
with zipfile.ZipFile(io.BytesIO(data)) as z:
    if sorted(z.namelist()) != ["README.md", "hook.lua", "manifest.yaml"]:
        raise SystemExit("预览文件不匹配")
    for name in z.namelist():
        (directory / name).write_bytes(z.read(name))
