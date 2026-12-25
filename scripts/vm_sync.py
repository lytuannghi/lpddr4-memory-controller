#!/usr/bin/env python3
"""Sync git-tracked and non-ignored files to eda-vm:/home/student/lpddr4_work cleanly."""
import argparse
import hashlib
import io
import subprocess
import sys
import tarfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
TEXT_SUFFIXES = {
    ".v", ".vh", ".sv", ".svh", ".py", ".sh", ".json", ".sdc",
    ".sby", ".eqy", ".md", ".txt", ".yml", ".yaml", ".cfg", ".mk",
}


def list_sync_files() -> list[str]:
    proc = subprocess.run(
        ["git", "-C", str(REPO_ROOT), "ls-files", "-co", "--exclude-standard"],
        capture_output=True,
        text=True,
        check=True,
    )
    files = []
    for line in proc.stdout.splitlines():
        rel = line.strip()
        if not rel:
            continue
        p = REPO_ROOT / rel
        if p.is_symlink() or not p.is_file():
            continue
        files.append(rel)
    return sorted(set(files))


def build_tar_bytes(files: list[str]) -> tuple[bytes, str]:
    buf = io.BytesIO()
    digest = hashlib.sha256()
    with tarfile.open(fileobj=buf, mode="w:gz") as tf:
        for rel in files:
            fpath = REPO_ROOT / rel
            data = fpath.read_bytes()
            if fpath.suffix.lower() in TEXT_SUFFIXES or fpath.name == "Makefile":
                data = data.replace(b"\r\n", b"\n")
            digest.update(rel.encode("utf-8") + b"\0")
            digest.update(hashlib.sha256(data).digest())
            info = tarfile.TarInfo(name=rel.replace("\\", "/"))
            info.size = len(data)
            info.mode = 0o755 if fpath.suffix.lower() == ".sh" else 0o644
            tf.addfile(info, io.BytesIO(data))
    return buf.getvalue(), digest.hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", default="eda-vm")
    parser.add_argument("--remote-dir", default="/home/student/lpddr4_work")
    parser.add_argument("--cmd", default=None, help="Optional bash command to run in remote-dir after sync")
    parser.add_argument("--no-sync", action="store_true")
    parser.add_argument("--pull-reports", action="store_true", help="Pull remote reports/ back into local repo")
    args = parser.parse_args()

    if not args.no_sync:
        files = list_sync_files()
        payload, manifest_sha = build_tar_bytes(files)
        remote_setup = (
            f"mkdir -p {args.remote_dir} && "
            f"tar -xzf - -C {args.remote_dir}"
        )
        proc = subprocess.run(
            ["ssh", "-o", "BatchMode=yes", args.host, remote_setup],
            input=payload,
            check=False,
        )
        if proc.returncode != 0:
            print(f"[vm_sync] ERROR: sync failed with code {proc.returncode}", file=sys.stderr)
            return proc.returncode
        print(f"[vm_sync] Synced {len(files)} files ({len(payload)} bytes) manifest_sha256={manifest_sha}")

    if args.cmd:
        script = f"set -e\ncd {args.remote_dir}\n{args.cmd.replace(chr(13), '')}\n"
        proc = subprocess.run(
            ["ssh", "-o", "BatchMode=yes", args.host, "bash -s"],
            input=script.encode("utf-8"),
            check=False,
        )
        if proc.returncode != 0:
            return proc.returncode

    if args.pull_reports:
        fetch = subprocess.run(
            ["ssh", "-o", "BatchMode=yes", args.host, f"tar -czf - -C {args.remote_dir} reports"],
            capture_output=True,
            check=False,
        )
        if fetch.returncode != 0:
            print(f"[vm_sync] ERROR: pull-reports failed: {fetch.stderr.decode(errors='replace')}", file=sys.stderr)
            return fetch.returncode
        with tarfile.open(fileobj=io.BytesIO(fetch.stdout), mode="r:gz") as tf:
            tf.extractall(REPO_ROOT)
        print(f"[vm_sync] Pulled reports/ ({len(fetch.stdout)} bytes) -> {REPO_ROOT / 'reports'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
