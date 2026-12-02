#!/usr/bin/env python3
"""Build gzipped sparse ext4 templates (EXS1 format) for Windows LineageOS data.img."""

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


def find_mke2fs() -> str:
    """Locate the mke2fs binary across standard PATH and sbin locations."""
    for candidate in (shutil.which("mke2fs"), "/usr/sbin/mke2fs", "/sbin/mke2fs"):
        if candidate and os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    raise FileNotFoundError("mke2fs not found in PATH, /usr/sbin, or /sbin")


def pack_sparse_ext4(src_img: str, out_gz: str, total_size: int) -> int:
    """Pack non-zero 4 KiB blocks of a sparse ext4 image into EXS1 gzip format."""
    written_data = 0
    zero_block = b"\x00" * BLOCK_SIZE
    os.makedirs(os.path.dirname(os.path.abspath(out_gz)), exist_ok=True)
    with open(src_img, "rb") as f_in, open(out_gz, "wb") as raw_out:
        with gzip.GzipFile(fileobj=raw_out, mode="wb", compresslevel=9, mtime=0) as gz:
            gz.write(MAGIC + struct.pack("<Q", total_size))
            off = 0
            fd = f_in.fileno()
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
                os.lseek(fd, data_off, os.SEEK_SET)
                # Align start down to BLOCK_SIZE if needed
                aligned_start = (data_off // BLOCK_SIZE) * BLOCK_SIZE
                if aligned_start != data_off:
                    os.lseek(fd, aligned_start, os.SEEK_SET)
                cur = aligned_start
                rem = hole_off - cur
                while rem > 0:
                    to_read = min(rem, 1024 * 1024)
                    # Keep chunk multiple of BLOCK_SIZE when possible
                    if to_read > BLOCK_SIZE:
                        to_read = (to_read // BLOCK_SIZE) * BLOCK_SIZE
                    chunk = f_in.read(to_read)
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
                    rem -= len(chunk)
                off = max(hole_off, cur)
            gz.write(struct.pack("<QI", 0, 0))
    return written_data


def build_template(mke2fs: str, out_dir: str, size_gb: int) -> str:
    """Create and pack one sparse ext4 image template of size_gb GiB."""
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
    gz_bytes = os.path.getsize(out_gz)
    print(f"Built {out_gz} ({size_gb} GiB virtual, {nz // 1024} KiB non-zero, {gz_bytes} bytes gz)")
    return out_gz


def main() -> int:
    if len(sys.argv) < 2:
        print(f"Usage: {sys.argv[0]} <out_dir> [sizes_gb...]", file=sys.stderr)
        return 1
    out_dir = sys.argv[1]
    sizes = [int(a) for a in sys.argv[2:]] if len(sys.argv) > 2 else list(DEFAULT_SIZES_GB)
    mke2fs = find_mke2fs()
    os.makedirs(out_dir, exist_ok=True)
    for gb in sizes:
        if gb <= 0:
            raise ValueError(f"Invalid size GB: {gb}")
        build_template(mke2fs, out_dir, gb)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
