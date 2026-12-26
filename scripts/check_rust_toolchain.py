#!/usr/bin/env python3
"""Ensure the Docker builder uses the Rust version pinned for development/CI."""

from pathlib import Path
import re
import sys
import tomllib


def check_versions(toolchain: str, dockerfile: str) -> str:
    channel = tomllib.loads(toolchain).get("toolchain", {}).get("channel")
    if not isinstance(channel, str) or not channel.strip():
        raise ValueError("rust-toolchain.toml must set toolchain.channel")

    # Only global ARGs (before the first FROM) supply the builder image tag.
    globals_text = re.split(r"^\s*FROM\s", dockerfile, maxsplit=1,
                            flags=re.MULTILINE | re.IGNORECASE)[0]
    versions = re.findall(r"^\s*ARG\s+RUST_VERSION=([^\s]+)\s*$",
                          globals_text, flags=re.MULTILINE | re.IGNORECASE)
    if len(versions) != 1:
        raise ValueError("backend/Dockerfile must declare one global ARG RUST_VERSION=<version>")
    docker_version = versions[0].strip('"\'')
    if docker_version != channel:
        raise ValueError(
            f"Rust version mismatch: rust-toolchain.toml={channel}, "
            f"backend/Dockerfile={docker_version}. Update both pins together."
        )
    return channel


def main() -> int:
    root = Path(__file__).resolve().parent.parent
    try:
        version = check_versions(
            (root / "rust-toolchain.toml").read_text(encoding="utf-8"),
            (root / "backend/Dockerfile").read_text(encoding="utf-8"),
        )
    except (OSError, ValueError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1
    print(f"Rust toolchain versions match: {version}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
