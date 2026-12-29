"""Pack the shared 256 KiB boot loader read into a contiguous HFS file."""
import os
from pathlib import Path
import subprocess
import tempfile

boot = Path("boot").read_bytes()
test = Path("test").read_bytes()
assert len(boot) <= 1024 and boot.count(b"PAYLDOFF") == 1
assert len(test) < 65536 and test.startswith(bytes.fromhex("46fc2700"))
disk = Path("CacheBoot.dsk")
with tempfile.TemporaryDirectory() as tmp:
    os.environ["HOME"] = tmp
    image = Path(tmp) / "image"
    image.write_bytes(bytes(800 * 1024))
    payload = Path(tmp) / "Payload"
    payload.write_bytes(test.ljust(256 * 1024, b"\0"))
    subprocess.run(["hformat", "-l", "CacheBoot", image], check=True)
    subprocess.run(["hcopy", "-r", payload, ":Payload"], check=True)
    subprocess.run(["humount"], check=True)
    data = bytearray(image.read_bytes())
    offset = data.index(payload.read_bytes())
    assert offset >= 1536 and offset % 512 == 0
    data[:len(boot)] = boot
    marker = boot.index(b"PAYLDOFF") + 8
    data[marker:marker+4] = offset.to_bytes(4, "big")
    disk.write_bytes(data)
