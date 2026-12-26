#!/usr/bin/env python3
"""Regression tests for the Docker/toolchain drift check."""

import unittest

from check_rust_toolchain import check_versions


class RustToolchainTests(unittest.TestCase):
    toolchain = '[toolchain]\nchannel = "1.96.1"\n'
    dockerfile = 'ARG RUST_VERSION=1.96.1\nFROM rust:${RUST_VERSION}-slim-bookworm AS base\n'

    def test_matching_versions(self):
        self.assertEqual(check_versions(self.toolchain, self.dockerfile), "1.96.1")

    def test_docker_only_bump_fails(self):
        with self.assertRaisesRegex(ValueError, "Rust version mismatch"):
            check_versions(self.toolchain, self.dockerfile.replace("1.96.1", "1.97.0"))

    def test_toolchain_only_bump_fails(self):
        with self.assertRaisesRegex(ValueError, "Rust version mismatch"):
            check_versions(self.toolchain.replace("1.96.1", "1.97.0"), self.dockerfile)

    def test_bumping_both_versions_passes(self):
        self.assertEqual(check_versions(self.toolchain.replace("1.96.1", "1.97.0"),
                                        self.dockerfile.replace("1.96.1", "1.97.0")), "1.97.0")

    def test_missing_global_argument_fails(self):
        with self.assertRaisesRegex(ValueError, "one global ARG"):
            check_versions(self.toolchain, "FROM rust:1.96.1\nARG RUST_VERSION=1.96.1\n")

    def test_duplicate_global_arguments_fail(self):
        with self.assertRaisesRegex(ValueError, "one global ARG"):
            check_versions(self.toolchain, "ARG RUST_VERSION=1.96.1\n" + self.dockerfile)

    def test_missing_channel_fails(self):
        with self.assertRaisesRegex(ValueError, "toolchain.channel"):
            check_versions('[other]\nchannel = "1.96.1"', self.dockerfile)

    def test_comments_and_crlf_are_supported(self):
        self.assertEqual(check_versions(self.toolchain + '# ignored\n',
                                        '# ARG RUST_VERSION=0.0.0\r\n' +
                                        self.dockerfile.replace('\n', '\r\n')), "1.96.1")


if __name__ == "__main__":
    unittest.main()
