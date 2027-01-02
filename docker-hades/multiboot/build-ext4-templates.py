#!/usr/bin/env python3
"""Build and verify gzipped sparse ext4 templates (EXS1 format) for Windows LineageOS data.img."""

import gzip
import os
import shutil
import struct
import subprocess
import sys
import tempfile

MAGIC = b"EXS1"
BLOCK_SIZE = 4096
DEFAULT_SIZES_GB = (8, 16, 32, 64, 128)


def find_tool(name: str) -> str:
    """Locate an e2fsprogs binary across PATH, /usr/sbin, and /sbin."""
    for candidate in (shutil.which(name), f"/usr/sbin/{name}", f"/sbin/{name}"):
        if candidate and os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    raise FileNotFoundError(f"{name} not found in PATH, /usr/sbin, or /sbin")


def read_exact_at(fd: int, offset: int, size: int) -> bytes:
    """Read up to size bytes starting at offset using unbuffered pread."""
    chunks = []
    rem = size
    cur = offset
    while rem > 0:
        data = os.pread(fd, rem, cur)
        if not data:
            break
        chunks.append(data)
        cur += len(data)
        rem -= len(data)
    return b"".join(chunks)


def pack_sparse_ext4(src_img: str, out_gz: str, total_size: int) -> int:
    """Pack non-zero 4 KiB blocks of a sparse ext4 image into EXS1 gzip format using unbuffered pread."""
    written_data = 0
    zero_block = b"\x00" * BLOCK_SIZE
    os.makedirs(os.path.dirname(os.path.abspath(out_gz)), exist_ok=True)
    fd = os.open(src_img, os.O_RDONLY)
    try:
        with open(out_gz, "wb") as raw_out:
            with gzip.GzipFile(fileobj=raw_out, mode="wb", compresslevel=9, mtime=0) as gz:
                gz.write(MAGIC + struct.pack("<Q", total_size))
                off = 0
                while off < total_size:
                    try:
                        data_off = os.lseek(fd, off, os.SEEK_DATA)
                    except OSError:
                        break
                    if data_off >= total_size:
                        break
                    hole_off = os.lseek(fd, data_off, os.SEEK_HOLE)
                    if hole_off > total_size:
                        hole_off = total_size
                    cur = (data_off // BLOCK_SIZE) * BLOCK_SIZE
                    end = min(total_size, ((hole_off + BLOCK_SIZE - 1) // BLOCK_SIZE) * BLOCK_SIZE)
                    while cur < end:
                        to_read = min(end - cur, 1024 * 1024)
                        if to_read > BLOCK_SIZE:
                            to_read = (to_read // BLOCK_SIZE) * BLOCK_SIZE
                        chunk = read_exact_at(fd, cur, to_read)
                        if not chunk:
                            break
                        for pos in range(0, len(chunk), BLOCK_SIZE):
                            blk = chunk[pos : pos + BLOCK_SIZE]
                            if len(blk) == BLOCK_SIZE and blk == zero_block:
                                continue
                            if not any(blk):
                                continue
                            gz.write(struct.pack("<QI", cur + pos, len(blk)))
                            gz.write(blk)
                            written_data += len(blk)
                        cur += len(chunk)
                    off = max(hole_off, cur)
                gz.write(struct.pack("<QI", 0, 0))
    finally:
        os.close(fd)
    return written_data


def verify_template(e2fsck: str, gz_path: str, expected_size: int, tmpdir: str) -> None:
    """Unpack EXS1 template into a sparse image and verify filesystem + journal via e2fsck -fn."""
    check_img = os.path.join(tmpdir, "verify.img")
    with gzip.open(gz_path, "rb") as gz, open(check_img, "wb") as f:
        magic = gz.read(4)
        if magic != MAGIC:
            raise RuntimeError(f"Bad EXS1 magic in {gz_path}: {magic!r}")
        (total_size,) = struct.unpack("<Q", gz.read(8))
        if total_size != expected_size:
            raise RuntimeError(f"Size mismatch in {gz_path}: {total_size} != {expected_size}")
        f.truncate(total_size)
        while True:
            hdr = gz.read(12)
            if len(hdr) != 12:
                raise RuntimeError(f"Truncated EXS1 record header in {gz_path}")
            off, length = struct.unpack("<QI", hdr)
            if length == 0:
                break
            data = gz.read(length)
            if len(data) != length:
                raise RuntimeError(f"Truncated EXS1 record payload in {gz_path}")
            f.seek(off)
            f.write(data)
    try:
        res = subprocess.run([e2fsck, "-fn", check_img], capture_output=True, text=True)
        if res.returncode != 0:
            raise RuntimeError(f"e2fsck failed ({res.returncode}) for {gz_path}:\n{res.stdout}\n{res.stderr}")
    finally:
        if os.path.exists(check_img):
            os.remove(check_img)


def build_template(mke2fs: str, e2fsck: str, out_dir: str, size_gb: int) -> str:
    """Create, pack, and round-trip verify one sparse ext4 image template of size_gb GiB."""
    total_size = size_gb * (1024**3)
    out_gz = os.path.join(out_dir, f"ext4-data-{size_gb}g.exs.gz")
    with tempfile.TemporaryDirectory(prefix=f"exs-{size_gb}g-") as tmpdir:
        img_path = os.path.join(tmpdir, f"data-{size_gb}g.img")
        with open(img_path, "wb") as f:
            f.truncate(total_size)
        subprocess.run(
            [mke2fs, "-q", "-F", "-t", "ext4", "-b", str(BLOCK_SIZE), "-O", "^orphan_file", "-m", "0", "-L", "data", img_path],
            check=True,
        )
        nz = pack_sparse_ext4(img_path, out_gz, total_size)
        os.remove(img_path)
        verify_template(e2fsck, out_gz, total_size, tmpdir)
    gz_bytes = os.path.getsize(out_gz)
    print(f"Built & verified {out_gz} ({size_gb} GiB virtual, {nz // 1024} KiB non-zero, {gz_bytes} bytes gz)")
    return out_gz


def main() -> int:
    if len(sys.argv) < 2:
        print(f"Usage: {sys.argv[0]} <out_dir> [sizes_gb...]", file=sys.stderr)
        return 1
    out_dir = sys.argv[1]
    sizes = [int(a) for a in sys.argv[2:]] if len(sys.argv) > 2 else list(DEFAULT_SIZES_GB)
    mke2fs = find_tool("mke2fs")
    e2fsck = find_tool("e2fsck")
    os.makedirs(out_dir, exist_ok=True)
    for gb in sizes:
        if gb <= 0:
            raise ValueError(f"Invalid size GB: {gb}")
        build_template(mke2fs, e2fsck, out_dir, gb)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
