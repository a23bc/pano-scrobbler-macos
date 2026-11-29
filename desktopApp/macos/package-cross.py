#!/usr/bin/env python3
"""Package the desktop JVM app for the other macOS CPU architecture.

jpackage creates the application layout on the host. Its launcher and runtime
must both be replaced; renaming an Intel DMG does not make an ARM application.
Target Java binaries come from the caller's JDK/JRE, never from the host JDK.
"""

import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import zipfile


def run(*args):
    subprocess.run([str(arg) for arg in args], check=True)


def java_release(home):
    values = {}
    for line in (home / "release").read_text().splitlines():
        key, separator, value = line.partition("=")
        if separator:
            values[key] = value.strip('"')
    return values


def check_arch(path, arch):
    actual = subprocess.check_output(["lipo", "-archs", str(path)], text=True).split()
    if arch not in actual:
        raise RuntimeError(f"Wrong architecture in {path}: {actual}; expected {arch}")


def is_macho(path):
    if path.is_symlink() or not path.is_file():
        return False
    with path.open("rb") as stream:
        return stream.read(4) in (
            b"\xfe\xed\xfa\xce", b"\xce\xfa\xed\xfe",
            b"\xfe\xed\xfa\xcf", b"\xcf\xfa\xed\xfe",
            b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca",
            b"\xca\xfe\xba\xbf", b"\xbf\xba\xfe\xca",
        )


def sign_sqlite(app_dir, arch, temporary):
    resource_arch = "arm64" if arch == "arm64" else "x64"
    native_name = f"natives/osx_{resource_arch}/libsqliteJni.dylib"
    found = 0
    for jar_path in app_dir.glob("*.jar"):
        with zipfile.ZipFile(jar_path) as jar:
            if native_name not in jar.namelist():
                continue
            if any(name.upper().endswith((".SF", ".RSA", ".DSA", ".EC"))
                   and name.startswith("META-INF/") for name in jar.namelist()):
                raise RuntimeError(f"Cannot update a signed JAR: {jar_path.name}")
            native = temporary / "libsqliteJni.dylib"
            native.write_bytes(jar.read(native_name))
            check_arch(native, arch)
            # SQLite's macOS ARM JNI resource is distributed without a code
            # signature. Sign before it is extracted and loaded on the M1.
            run("codesign", "--force", "--sign", "-", native)
            run("codesign", "--verify", "--strict", native)
            signed_native = native.read_bytes()
            replacement = temporary / jar_path.name
            with zipfile.ZipFile(replacement, "w") as output:
                for entry in jar.infolist():
                    data = signed_native if entry.filename == native_name else jar.read(entry)
                    output.writestr(entry, data)
        shutil.copyfile(replacement, jar_path)
        found += 1
    if found != 1:
        raise RuntimeError(f"Expected one target SQLite JNI resource, found {found}")
    print(f"Verified and signed SQLite JNI for {arch}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("source-app", "output-dir", "dmg", "target-jdk",
                 "target-runtime", "host-jdk", "skiko-jar", "entitlements"):
        parser.add_argument(f"--{name}", required=True, type=Path)
    parser.add_argument("--arch", required=True, choices=("arm64", "x86_64"))
    args = parser.parse_args()
    resource_arch = "arm64" if args.arch == "arm64" else "x64"
    target_name = f"macos-{resource_arch}"
    for home in (args.target_jdk, args.target_runtime):
        release = java_release(home)
        if release["OS_ARCH"] not in (args.arch, "aarch64" if args.arch == "arm64" else "amd64"):
            raise RuntimeError(f"{home} is not a {args.arch} Java distribution")
        if release.get("OS_NAME") != "Darwin" or not release["JAVA_VERSION"].startswith("25."):
            raise RuntimeError(f"{home} must be a macOS Java 25 distribution")
    runtime_bundle = args.target_runtime.resolve().parent.parent
    if args.target_runtime.name != "Home" or args.target_runtime.parent.name != "Contents":
        raise RuntimeError("target-runtime must point to a macOS JDK/JRE's Contents/Home")
    app = args.output_dir.resolve() / args.source_app.name
    if app == args.source_app.resolve() or app in args.source_app.resolve().parents:
        raise RuntimeError("Output must be separate from the source application")
    args.output_dir.mkdir(parents=True, exist_ok=True)
    if app.exists():
        shutil.rmtree(app)
    run("ditto", args.source_app, app)
    contents = app / "Contents"
    app_dir = contents / "app"
    runtime = contents / "runtime"
    shutil.rmtree(runtime)
    run("ditto", runtime_bundle, runtime)
    run("codesign", "--verify", "--deep", "--strict", runtime)

    with tempfile.TemporaryDirectory(prefix="pano-cross-package-") as temp:
        temporary = Path(temp)
        run(args.host_jdk / "bin/jimage", "extract", "--dir", temporary,
            "--include", "glob:**/jdk/jpackage/internal/resources/jpackageapplauncher",
            args.target_jdk / "lib/modules")
        launcher_resource = temporary / "jdk.jpackage/jdk/jpackage/internal/resources/jpackageapplauncher"
        launcher = contents / "MacOS" / args.source_app.stem
        shutil.copyfile(launcher_resource, launcher)
        launcher.chmod(0o755)
        check_arch(launcher, args.arch)

        # Compose's host packaging step extracts only the host Skiko library.
        # Use the original dependency JAR to supply its matching target binary.
        for native in app_dir.glob("libskiko-macos-*.dylib*"):
            native.unlink()
        skiko_name = f"libskiko-{target_name}.dylib"
        with zipfile.ZipFile(args.skiko_jar) as jar:
            data = jar.read(skiko_name)
            expected = jar.read(skiko_name + ".sha256").decode().strip()
            if hashlib.sha256(data).hexdigest() != expected:
                raise RuntimeError("Skiko library checksum mismatch")
            (app_dir / skiko_name).write_bytes(data)
            (app_dir / (skiko_name + ".sha256")).write_text(expected)
        run("codesign", "--verify", "--strict", app_dir / skiko_name)
        sign_sqlite(app_dir, args.arch, temporary)

    config_classes = []
    for jar_path in app_dir.glob("composeApp-jvm-*.jar"):
        with zipfile.ZipFile(jar_path) as jar:
            config_classes.extend(jar.read(name) for name in jar.namelist()
                                  if name.endswith("/BuildKonfig.class"))
    if len(config_classes) != 1 or target_name.encode() not in config_classes[0]:
        raise RuntimeError("Application architecture constant does not match the target")
    native = app_dir / "resources" / target_name / "libpano_native_components.dylib"
    run("codesign", "--force", "--sign", "-", native)
    run("codesign", "--force", "--sign", "-", "--options", "runtime",
        "--entitlements", args.entitlements, launcher)

    info_path = contents / "Info.plist"
    with info_path.open("rb") as stream:
        info = plistlib.load(stream)
    info["LSArchitecturePriority"] = [args.arch]
    with info_path.open("wb") as stream:
        plistlib.dump(info, stream, sort_keys=False)

    checked = 0
    for path in app.rglob("*"):
        if is_macho(path):
            check_arch(path, args.arch)
            checked += 1
    run("codesign", "--force", "--sign", "-", "--options", "runtime",
        "--entitlements", args.entitlements, app)
    run("codesign", "--verify", "--deep", "--strict", app)
    print(f"Verified {checked} Mach-O files for {args.arch}; app signature passed", flush=True)

    applications_link = args.output_dir / "Applications"
    if not applications_link.is_symlink():
        applications_link.symlink_to("/Applications")
    args.dmg.parent.mkdir(parents=True, exist_ok=True)
    partial_dmg = args.dmg.with_name(args.dmg.stem + ".partial.dmg")
    run("hdiutil", "create", "-ov", "-fs", "HFS+", "-format", "UDZO",
        "-volname", args.source_app.stem, "-srcfolder", args.output_dir, partial_dmg)
    run("hdiutil", "verify", partial_dmg)
    os.replace(partial_dmg, args.dmg)
    digest = hashlib.sha256()
    with args.dmg.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    args.dmg.with_name(args.dmg.name + ".sha256").write_text(
        f"{digest.hexdigest()}  {args.dmg.name}\n")
    print(f"Created {args.dmg}\nSHA-256: {digest.hexdigest()}", flush=True)


if __name__ == "__main__":
    main()
