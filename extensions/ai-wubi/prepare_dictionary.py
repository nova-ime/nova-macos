"""Fetch pinned public input tables and verify them before installation."""
import hashlib
from pathlib import Path
from urllib.request import urlopen

root = Path(__file__).resolve().parent
revision = "84a20e47ea0f5844090a36713526dc927a6b6b82"
base = f"https://raw.githubusercontent.com/KyleBing/rime-wubi86-jidian/{revision}/"
for row in (root / "dictionary.sha256").read_text().splitlines():
    digest, name = row.split()
    path = root / name
    if path.is_file() and hashlib.sha256(path.read_bytes()).hexdigest() == digest:
        continue
    with urlopen(base + name, timeout=60) as response:
        data = response.read()
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError(f"Unexpected checksum for {name}")
    path.write_bytes(data)
