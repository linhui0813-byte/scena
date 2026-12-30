#!/usr/bin/env python3
"""Bundle libmpv.2.dylib and its transitive non-system dylibs into Scena.app.

Layout:
  <frameworks-dir>/libmpv.2.dylib
      LC_ID_DYLIB:  @rpath/libmpv.2.dylib
      LC_LOAD_DYLIB: @loader_path/libmpv/<dep>
  <frameworks-dir>/libmpv/<dep>
      LC_ID_DYLIB:  @loader_path/<dep>
      LC_LOAD_DYLIB: @loader_path/<other_dep> (or @loader_path/../libmpv.2.dylib)

System libraries (/System/*, /usr/lib/*) are left untouched. Every bundled
non-system dependency (/opt/homebrew/*, /usr/local/*, etc.) is copied, made
writable for install_name_tool rewriting, chmod'd to 0755, and verified to have
zero remaining /opt/homebrew or /usr/local load paths or rpaths.
"""
from __future__ import annotations

import argparse
import collections
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from typing import Callable, Iterable

SYSTEM_PREFIXES = ("/System/", "/usr/lib/")
FORBIDDEN_LOAD_PREFIXES = ("/opt/homebrew/", "/usr/local/")
ROOT_TARGET_NAME = "libmpv.2.dylib"
DEPS_SUBDIR_NAME = "libmpv"


def is_system_path(path: str) -> bool:
    return path.startswith(SYSTEM_PREFIXES)


def is_forbidden_external_path(path: str) -> bool:
    return path.startswith(FORBIDDEN_LOAD_PREFIXES)


def parse_otool_id(output: str) -> str | None:
    lines = [line.strip() for line in output.splitlines() if line.strip()]
    if len(lines) >= 2:
        return lines[1]
    return None


def parse_otool_libraries(output: str, *, self_id: str | None = None) -> list[str]:
    """Extract load-command dylib paths from `otool -L`, skipping the dylib's own LC_ID_DYLIB."""
    result: list[str] = []
    skipped_self = False
    for raw in output.splitlines()[1:]:
        line = raw.strip()
        if not line:
            continue
        path = line.split(" (", 1)[0].strip()
        if not path:
            continue
        if not skipped_self and self_id and path == self_id:
            skipped_self = True
            continue
        result.append(path)
    return result


def parse_otool_rpaths(output: str) -> list[str]:
    """Extract LC_RPATH path strings from `otool -l`."""
    rpaths: list[str] = []
    blocks = re.findall(r"cmd LC_RPATH(.*?)(?=Load command |\Z)", output, re.S)
    for block in blocks:
        m = re.search(r"\bpath\s+(.+?)\s+\(offset\s+\d+\)", block)
        if m:
            rpaths.append(m.group(1).strip())
    return rpaths


def resolve_dylib_reference(
    ref: str,
    *,
    loader_path: str,
    rpaths: Iterable[str],
    executable_path: str | None = None,
    exists_fn: Callable[[str], bool] = os.path.exists,
    realpath_fn: Callable[[str], str] = os.path.realpath,
) -> str | None:
    """Resolve a Mach-O install name (@loader_path, @rpath, @executable_path, or absolute)."""
    if is_system_path(ref):
        return None
    loader_dir = os.path.dirname(loader_path)
    if ref.startswith("@loader_path/"):
        candidate = os.path.normpath(os.path.join(loader_dir, ref[len("@loader_path/"):]))
        return realpath_fn(candidate) if exists_fn(candidate) else None
    if ref.startswith("@executable_path/"):
        if not executable_path:
            return None
        candidate = os.path.normpath(
            os.path.join(os.path.dirname(executable_path), ref[len("@executable_path/"):])
        )
        return realpath_fn(candidate) if exists_fn(candidate) else None
    if ref.startswith("@rpath/"):
        rel = ref[len("@rpath/"):]
        search_dirs: list[str] = []
        for rp in rpaths:
            if rp.startswith("@loader_path"):
                suffix = rp[len("@loader_path"):].lstrip("/")
                search_dirs.append(os.path.normpath(os.path.join(loader_dir, suffix)))
            elif rp.startswith("@executable_path") and executable_path:
                suffix = rp[len("@executable_path"):].lstrip("/")
                search_dirs.append(
                    os.path.normpath(os.path.join(os.path.dirname(executable_path), suffix))
                )
            elif rp.startswith("/"):
                search_dirs.append(os.path.normpath(rp))
        if loader_dir not in search_dirs:
            search_dirs.append(loader_dir)
        for base in search_dirs:
            candidate = os.path.normpath(os.path.join(base, rel))
            if exists_fn(candidate):
                return realpath_fn(candidate)
        return None
    if ref.startswith("/"):
        return realpath_fn(ref) if exists_fn(ref) else None
    return None


def assign_bundle_names(realpaths: Iterable[str], root_realpath: str) -> dict[str, str]:
    """Assign deterministic collision-free bundle filenames keyed by resolved realpath.

    The root library maps to `ROOT_TARGET_NAME` (`libmpv.2.dylib`), placed in
    `Contents/Frameworks/`. All other dependencies map to unique basenames placed
    in `Contents/Frameworks/libmpv/`.
    """
    mapping: dict[str, str] = {root_realpath: ROOT_TARGET_NAME}
    used_dep_names: set[str] = set()
    by_basename: dict[str, list[str]] = collections.defaultdict(list)
    for rp in sorted(set(realpaths)):
        if rp == root_realpath:
            continue
        by_basename[os.path.basename(rp)].append(rp)

    for base, paths in sorted(by_basename.items()):
        if len(paths) == 1:
            candidate = base
            if candidate in used_dep_names:
                digest = hashlib.sha256(paths[0].encode("utf-8")).hexdigest()[:8]
                stem, ext = os.path.splitext(base)
                candidate = f"{stem}-{digest}{ext}"
            used_dep_names.add(candidate)
            mapping[paths[0]] = candidate
            continue

        # Disambiguate distinct realpaths that share the same basename.
        for rp in paths:
            digest = hashlib.sha256(rp.encode("utf-8")).hexdigest()[:8]
            stem, ext = os.path.splitext(base)
            candidate = f"{stem}-{digest}{ext}"
            counter = 1
            while candidate in used_dep_names:
                candidate = f"{stem}-{digest}-{counter}{ext}"
                counter += 1
            used_dep_names.add(candidate)
            mapping[rp] = candidate
    return mapping


def _run(cmd: list[str]) -> str:
    proc = subprocess.run(cmd, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    return proc.stdout


def inspect_macho(path: str) -> tuple[str | None, list[str], list[str]]:
    self_id = parse_otool_id(_run(["otool", "-D", path]))
    deps = parse_otool_libraries(_run(["otool", "-L", path]), self_id=self_id)
    rpaths = parse_otool_rpaths(_run(["otool", "-l", path]))
    return self_id, deps, rpaths


def discover_dependency_graph(
    source_path: str,
    *,
    inspect_fn: Callable[[str], tuple[str | None, list[str], list[str]]] = inspect_macho,
    exists_fn: Callable[[str], bool] = os.path.exists,
    realpath_fn: Callable[[str], str] = os.path.realpath,
) -> tuple[str, dict[str, dict[str, object]]]:
    """Walk transitive non-system Mach-O dependencies starting from `source_path`."""
    if not exists_fn(source_path):
        raise FileNotFoundError(f"Source libmpv dylib not found: {source_path}")
    root_real = realpath_fn(source_path)
    nodes: dict[str, dict[str, object]] = {}
    queue: collections.deque[tuple[str, list[str]]] = collections.deque([(root_real, [])])

    while queue:
        cur, inherited_rpaths = queue.popleft()
        if cur in nodes:
            continue
        self_id, deps, own_rpaths = inspect_fn(cur)
        combined_rpaths = list(own_rpaths) + [r for r in inherited_rpaths if r not in own_rpaths]
        ref_map: dict[str, str] = {}
        for ref in deps:
            if is_system_path(ref):
                continue
            resolved = resolve_dylib_reference(
                ref,
                loader_path=cur,
                rpaths=combined_rpaths,
                executable_path=root_real,
                exists_fn=exists_fn,
                realpath_fn=realpath_fn,
            )
            if resolved is None:
                raise RuntimeError(f"Unresolved non-system dylib dependency '{ref}' referenced by '{cur}'")
            ref_map[ref] = resolved
            if resolved not in nodes:
                queue.append((resolved, combined_rpaths))
        nodes[cur] = {
            "self_id": self_id,
            "deps": deps,
            "rpaths": own_rpaths,
            "resolved_refs": ref_map,
        }
    return root_real, nodes


def rewrite_target_for_dep(
    *,
    owner_is_root: bool,
    target_is_root: bool,
    target_name: str,
) -> str:
    if owner_is_root:
        if target_is_root:
            return f"@rpath/{ROOT_TARGET_NAME}"
        return f"@loader_path/{DEPS_SUBDIR_NAME}/{target_name}"
    if target_is_root:
        return f"@loader_path/../{ROOT_TARGET_NAME}"
    return f"@loader_path/{target_name}"


def verify_no_external_refs(
    bundled_files: Iterable[Path],
    *,
    inspect_fn: Callable[[str], tuple[str | None, list[str], list[str]]] = inspect_macho,
) -> list[str]:
    violations: list[str] = []
    for path in sorted(bundled_files):
        self_id, deps, rpaths = inspect_fn(str(path))
        if self_id and is_forbidden_external_path(self_id):
            violations.append(f"{path}: LC_ID_DYLIB points to external prefix: {self_id}")
        for dep in deps:
            if is_forbidden_external_path(dep):
                violations.append(f"{path}: LC_LOAD_DYLIB points to external prefix: {dep}")
        for rp in rpaths:
            if is_forbidden_external_path(rp):
                violations.append(f"{path}: LC_RPATH points to external prefix: {rp}")
    return violations


def bundle_libmpv(source: Path, frameworks_dir: Path, *, dry_run: bool = False) -> dict[str, object]:
    root_real, nodes = discover_dependency_graph(str(source))
    name_map = assign_bundle_names(nodes.keys(), root_real)

    summary = {
        "source": str(source),
        "root_realpath": root_real,
        "frameworks_dir": str(frameworks_dir),
        "count": len(nodes),
        "total_bytes": sum(os.path.getsize(rp) for rp in nodes),
        "root_dylib": str(frameworks_dir / ROOT_TARGET_NAME),
        "deps_dir": str(frameworks_dir / DEPS_SUBDIR_NAME),
        "files": sorted(
            [
                ROOT_TARGET_NAME if rp == root_real else f"{DEPS_SUBDIR_NAME}/{name}"
                for rp, name in name_map.items()
            ]
        ),
    }
    if dry_run:
        return summary

    frameworks_dir.mkdir(parents=True, exist_ok=True)
    deps_dir = frameworks_dir / DEPS_SUBDIR_NAME
    root_dst = frameworks_dir / ROOT_TARGET_NAME

    stage_root = Path(tempfile.mkdtemp(prefix=".libmpv-stage-", dir=frameworks_dir))
    stage_deps = stage_root / DEPS_SUBDIR_NAME
    stage_deps.mkdir(parents=True, exist_ok=True)
    staged_files: list[Path] = []
    try:
        for rp, dest_name in name_map.items():
            is_root = rp == root_real
            dst = (stage_root / ROOT_TARGET_NAME) if is_root else (stage_deps / dest_name)
            shutil.copy2(rp, dst)
            os.chmod(dst, 0o644)

            info = nodes[rp]
            new_id = f"@rpath/{ROOT_TARGET_NAME}" if is_root else f"@loader_path/{dest_name}"
            cmd = ["install_name_tool", "-id", new_id]

            resolved_refs = info["resolved_refs"]
            assert isinstance(resolved_refs, dict)
            for old_ref, target_rp in sorted(resolved_refs.items()):
                target_is_root = target_rp == root_real
                new_ref = rewrite_target_for_dep(
                    owner_is_root=is_root,
                    target_is_root=target_is_root,
                    target_name=name_map[target_rp],
                )
                if old_ref != new_ref:
                    cmd.extend(["-change", old_ref, new_ref])

            own_rpaths = info["rpaths"]
            assert isinstance(own_rpaths, list)
            for rp_entry in own_rpaths:
                if is_forbidden_external_path(rp_entry):
                    cmd.extend(["-delete_rpath", rp_entry])

            cmd.append(str(dst))
            _run(cmd)
            os.chmod(dst, 0o755)
            staged_files.append(dst)

        violations = verify_no_external_refs(staged_files)
        if violations:
            raise RuntimeError(
                "Bundled libmpv still contains forbidden external paths:\n  "
                + "\n  ".join(violations)
            )

        # Swap staged artifacts into place cleanly.
        if deps_dir.exists():
            shutil.rmtree(deps_dir)
        if root_dst.exists() or root_dst.is_symlink():
            root_dst.unlink()
        shutil.move(str(stage_deps), str(deps_dir))
        shutil.move(str(stage_root / ROOT_TARGET_NAME), str(root_dst))
    finally:
        if stage_root.exists():
            shutil.rmtree(stage_root, ignore_errors=True)

    # Re-verify final paths on disk.
    final_files = [root_dst] + sorted(deps_dir.glob("*.dylib"))
    final_violations = verify_no_external_refs(final_files)
    if final_violations:
        raise RuntimeError(
            "Final bundled libmpv verification failed:\n  " + "\n  ".join(final_violations)
        )
    return summary


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--source",
        type=Path,
        default=Path("/opt/homebrew/lib/libmpv.2.dylib"),
        help="Path to source libmpv.2.dylib (default: /opt/homebrew/lib/libmpv.2.dylib)",
    )
    parser.add_argument(
        "--frameworks-dir",
        type=Path,
        required=True,
        help="Destination Frameworks directory (e.g. Scena.app/Contents/Frameworks)",
    )
    parser.add_argument("--dry-run", action="store_true", help="Inspect graph and print plan without copying.")
    parser.add_argument("--json", action="store_true", help="Emit JSON summary.")
    args = parser.parse_args(argv)

    try:
        summary = bundle_libmpv(args.source, args.frameworks_dir, dry_run=args.dry_run)
    except (OSError, RuntimeError, subprocess.CalledProcessError) as exc:
        detail = getattr(exc, "stderr", "") or str(exc)
        print(f"ERROR: bundle-libmpv failed: {detail}", file=sys.stderr)
        return 1

    if args.json:
        print(json.dumps(summary, indent=2))
    else:
        mib = summary["total_bytes"] / (1024 * 1024)
        action = "Would bundle" if args.dry_run else "Bundled"
        print(f"{action} {summary['count']} dylib(s) ({mib:.1f} MiB) into {args.frameworks_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
