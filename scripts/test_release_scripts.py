#!/usr/bin/env python3
"""Unit tests for Scena release, bundling, and plugin-check scripts."""
from __future__ import annotations

import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest
from unittest import mock

SCRIPTS_DIR = Path(__file__).resolve().parent
INSTALL_CEF = SCRIPTS_DIR / "install-linux-cef.sh"


def _load_module(name: str, filename: str):
    path = SCRIPTS_DIR / filename
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


bundle_libmpv = _load_module("bundle_libmpv", "bundle-libmpv.py")
sign_appcast = _load_module("sign_appcast", "sign-appcast.py")
cover_check = _load_module("weekly_plugin_cover_check", "weekly-plugin-cover-check.py")


class InstallLinuxCEFTests(unittest.TestCase):
    def test_print_manifest_valid_json(self) -> None:
        proc = subprocess.run(
            ["bash", str(INSTALL_CEF), "--print-manifest"],
            check=True,
            capture_output=True,
            text=True,
        )
        doc = json.loads(proc.stdout)
        self.assertEqual(doc["platform"], "linux64")
        self.assertEqual(doc["distribution"], "minimal")
        self.assertTrue(doc["url"].startswith("https://cef-builds.spotifycdn.com/"))
        self.assertRegex(doc["sha256"], r"^[0-9a-f]{64}$")
        self.assertEqual(doc["widevine_policy"], "optional-local-symlink-only-never-bundled")
        self.assertIn("libcef.so", doc["runtime_files"])

    def test_dry_run_honors_dest_and_no_widevine(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "custom-cef"
            proc = subprocess.run(
                ["bash", str(INSTALL_CEF), "--dry-run", "--dest", str(dest), "--no-widevine"],
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertIn("DRY RUN:", proc.stdout)
            self.assertIn(str(dest), proc.stdout)
            self.assertIn("disabled (--no-widevine)", proc.stdout)
            self.assertFalse(dest.exists())

    def test_local_archive_sha256_extract_and_verify_only(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            archive_src = root / "cef_binary_custom_linux64_minimal"
            (archive_src / "Release").mkdir(parents=True)
            (archive_src / "Resources" / "locales").mkdir(parents=True)
            (archive_src / "Release" / "libcef.so").write_bytes(b"fake-libcef")
            (archive_src / "Release" / "v8_context_snapshot.bin").write_bytes(b"fake-v8")
            (archive_src / "Release" / "libvk_swiftshader.so").write_bytes(b"fake-sw")
            (archive_src / "Resources" / "icudtl.dat").write_bytes(b"fake-icu")
            (archive_src / "Resources" / "resources.pak").write_bytes(b"fake-pak")
            (archive_src / "Resources" / "locales" / "en-US.pak").write_bytes(b"fake-en")

            tarball = root / "fake-cef.tar.xz"
            with tarfile.open(tarball, "w:xz") as tf:
                tf.add(archive_src, arcname=archive_src.name)
            digest = hashlib.sha256(tarball.read_bytes()).hexdigest()

            dest = root / "installed-cef"
            bad = subprocess.run(
                [
                    "bash",
                    str(INSTALL_CEF),
                    "--archive",
                    str(tarball),
                    "--sha256",
                    "0" * 64,
                    "--dest",
                    str(dest),
                    "--no-widevine",
                ],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(bad.returncode, 0)
            self.assertIn("SHA-256 mismatch", bad.stderr)
            self.assertFalse(dest.exists())

            subprocess.run(
                [
                    "bash",
                    str(INSTALL_CEF),
                    "--archive",
                    str(tarball),
                    "--sha256",
                    digest,
                    "--dest",
                    str(dest),
                    "--no-widevine",
                ],
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertTrue((dest / "libcef.so").is_file())
            self.assertTrue((dest / "icudtl.dat").is_file())
            self.assertTrue((dest / "resources.pak").is_file())
            self.assertTrue((dest / "locales" / "en-US.pak").is_file())
            self.assertTrue((dest / "cef-manifest.json").is_file())

            verify = subprocess.run(
                ["bash", str(INSTALL_CEF), "--verify-only", "--dest", str(dest)],
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertIn("OK: Verified CEF runtime", verify.stdout)

    def test_verify_only_fails_on_incomplete_dir(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            proc = subprocess.run(
                ["bash", str(INSTALL_CEF), "--verify-only", "--dest", tmp],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("incomplete", proc.stderr)


class SignAppcastTests(unittest.TestCase):
    def test_validate_app_defaults_require_notarized_true(self) -> None:
        import inspect

        sig = inspect.signature(sign_appcast.validate_app)
        self.assertIs(sig.parameters["require_notarized"].default, True)
        pkg_sig = inspect.signature(sign_appcast.package)
        self.assertIs(pkg_sig.parameters["require_notarized"].default, True)

    def test_validate_app_invokes_stapler_by_default(self) -> None:
        import plistlib

        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp) / "Scena.app"
            (app / "Contents").mkdir(parents=True)
            info = {
                **sign_appcast.REQUIRED,
                "CFBundleShortVersionString": "1.2.3",
                "CFBundleVersion": "42",
            }
            with (app / "Contents" / "Info.plist").open("wb") as fh:
                plistlib.dump(info, fh)

            calls: list[tuple[object, ...]] = []

            def fake_run(*cmd):
                calls.append(cmd)
                return ""

            with mock.patch.object(sign_appcast, "run", side_effect=fake_run):
                sign_appcast.validate_app(app)
            self.assertEqual(calls[0][0], "/usr/bin/codesign")
            self.assertEqual(calls[1], ("/usr/bin/xcrun", "stapler", "validate", app))

            calls.clear()
            with mock.patch.object(sign_appcast, "run", side_effect=fake_run):
                sign_appcast.validate_app(app, require_notarized=False)
            self.assertEqual(len(calls), 1)
            self.assertEqual(calls[0][0], "/usr/bin/codesign")


class BundleLibmpvTests(unittest.TestCase):
    def test_parse_otool_libraries_skips_self_id_only(self) -> None:
        sample = (
            "/opt/homebrew/opt/mpv/lib/libmpv.2.dylib:\n"
            "\t/opt/homebrew/opt/mpv/lib/libmpv.2.dylib (compatibility version 2.0.0, current version 2.0.0)\n"
            "\t/opt/homebrew/opt/libass/lib/libass.9.dylib (compatibility version 14.0.0, current version 14.2.0)\n"
            "\t/System/Library/Frameworks/Metal.framework/Versions/A/Metal (compatibility version 1.0.0, current version 1.0.0)\n"
        )
        deps = bundle_libmpv.parse_otool_libraries(sample, self_id="/opt/homebrew/opt/mpv/lib/libmpv.2.dylib")
        self.assertEqual(
            deps,
            [
                "/opt/homebrew/opt/libass/lib/libass.9.dylib",
                "/System/Library/Frameworks/Metal.framework/Versions/A/Metal",
            ],
        )

    def test_resolve_rpath_with_loader_path_and_symlink(self) -> None:
        known = {"/opt/homebrew/Cellar/brotli/1.2.1/lib/libbrotlicommon.1.dylib"}
        resolved = bundle_libmpv.resolve_dylib_reference(
            "@rpath/libbrotlicommon.1.dylib",
            loader_path="/opt/homebrew/Cellar/brotli/1.2.1/lib/libbrotlidec.1.2.1.dylib",
            rpaths=["@loader_path/../lib"],
            exists_fn=lambda p: p in known,
            realpath_fn=lambda p: p.replace(".1.dylib", ".1.2.1.dylib"),
        )
        self.assertEqual(resolved, "/opt/homebrew/Cellar/brotli/1.2.1/lib/libbrotlicommon.1.2.1.dylib")

    def test_assign_bundle_names_disambiguates_collisions(self) -> None:
        root = "/opt/homebrew/Cellar/mpv/0.42.0/lib/libmpv.2.dylib"
        dep_a = "/opt/homebrew/Cellar/pkgA/1.0/lib/libdup.1.dylib"
        dep_b = "/opt/homebrew/Cellar/pkgB/2.0/lib/libdup.1.dylib"
        names = bundle_libmpv.assign_bundle_names([root, dep_a, dep_b], root)
        self.assertEqual(names[root], "libmpv.2.dylib")
        self.assertNotEqual(names[dep_a], names[dep_b])
        self.assertTrue(names[dep_a].startswith("libdup.1-"))
        self.assertTrue(names[dep_b].startswith("libdup.1-"))

    def test_discover_graph_walks_transitive_and_skips_system(self) -> None:
        root = "/opt/homebrew/Cellar/mpv/0.42/lib/libmpv.2.dylib"
        dep_a = "/opt/homebrew/Cellar/a/1/lib/liba.1.dylib"
        dep_b = "/opt/homebrew/Cellar/b/1/lib/libb.1.dylib"
        fake_graph = {
            root: (root, [dep_a, "/usr/lib/libSystem.B.dylib"], []),
            dep_a: (dep_a, ["@rpath/libb.1.dylib"], ["@loader_path/../../../b/1/lib"]),
            dep_b: (dep_b, ["/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation"], []),
        }
        r_real, nodes = bundle_libmpv.discover_dependency_graph(
            "/opt/homebrew/lib/libmpv.2.dylib",
            inspect_fn=lambda p: fake_graph[p],
            exists_fn=lambda p: p in fake_graph or p == "/opt/homebrew/lib/libmpv.2.dylib",
            realpath_fn=lambda p: root if p == "/opt/homebrew/lib/libmpv.2.dylib" else p,
        )
        self.assertEqual(r_real, root)
        self.assertEqual(set(nodes.keys()), {root, dep_a, dep_b})

    def test_verify_no_external_refs_catches_homebrew_and_usr_local(self) -> None:
        fake = {
            "/tmp/libmpv.2.dylib": ("@rpath/libmpv.2.dylib", ["/opt/homebrew/lib/libfoo.dylib"], []),
            "/tmp/libfoo.dylib": ("/usr/local/lib/libfoo.dylib", [], ["/opt/homebrew/lib"]),
        }
        violations = bundle_libmpv.verify_no_external_refs(
            [Path("/tmp/libmpv.2.dylib"), Path("/tmp/libfoo.dylib")],
            inspect_fn=lambda p: fake[p],
        )
        self.assertEqual(len(violations), 3)

    def test_rewrite_target_layout(self) -> None:
        self.assertEqual(
            bundle_libmpv.rewrite_target_for_dep(owner_is_root=True, target_is_root=False, target_name="libass.9.dylib"),
            "@loader_path/libmpv/libass.9.dylib",
        )
        self.assertEqual(
            bundle_libmpv.rewrite_target_for_dep(owner_is_root=False, target_is_root=False, target_name="libass.9.dylib"),
            "@loader_path/libass.9.dylib",
        )
        self.assertEqual(
            bundle_libmpv.rewrite_target_for_dep(owner_is_root=False, target_is_root=True, target_name="libmpv.2.dylib"),
            "@loader_path/../libmpv.2.dylib",
        )


class CoverCheckTests(unittest.TestCase):
    def test_discovers_all_29_channel_manifests(self) -> None:
        manifests = cover_check.discover_channel_manifests()
        self.assertEqual(len(manifests), 29)
        slugs = [slug for slug, _ in manifests]
        self.assertIn("youtube", slugs)
        self.assertIn("kindle", slugs)
        self.assertIn("weread", slugs)

    def test_classify_http_responses(self) -> None:
        cls, _ = cover_check.classify_http_response(
            200,
            {},
            b"<html><title>Home</title></html>",
            initial_url="https://example.com/",
            final_url="https://example.com/",
        )
        self.assertEqual(cls, "ok")

        cls, _ = cover_check.classify_http_response(
            200,
            {},
            b"<html>Sign in</html>",
            initial_url="https://www.hulu.com/",
            final_url="https://registerdisney.go.com/login",
            auth_hosts=["registerdisney.go.com"],
        )
        self.assertEqual(cls, "auth-gated")

        cls, _ = cover_check.classify_http_response(
            451,
            {},
            b"Not available in your country",
            initial_url="https://example.com/",
            final_url="https://example.com/",
        )
        self.assertEqual(cls, "geo-blocked")

        cls, _ = cover_check.classify_http_response(
            403,
            {"cf-mitigated": "challenge"},
            b"Just a moment...",
            initial_url="https://example.com/",
            final_url="https://example.com/",
        )
        self.assertEqual(cls, "bot-challenged")

        cls, _ = cover_check.classify_http_response(
            500,
            {},
            b"Internal Server Error",
            initial_url="https://example.com/",
            final_url="https://example.com/",
        )
        self.assertEqual(cls, "error")


if __name__ == "__main__":
    unittest.main(verbosity=2)
