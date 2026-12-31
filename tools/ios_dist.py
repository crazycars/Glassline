#!/usr/bin/env python3
"""Собрать Glassline.app и упаковать неподписанный .ipa: ios_dist.py --build build/ios/port.

Запускается на macOS: нужны ibtool, actool, sips и codesign из Xcode (xcrun).
Подпись и установка — на стороне пользователя (Sideloadly/AltStore); подробности в docs/ios.md.
"""

import argparse
import json
import plistlib
import re
import shutil
import string
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUNDLE_ID = "space.mooncellar.rooftops"
MIN_OS = "14.0"

# (имя файла, pt-размер, scale, idiom) — обычный набор iPhone+iPad; источник app-icon-512.png
ICONS = [
    ("Icon-App-20x20@1x.png", "20x20", "1x", "ipad", 20),
    ("Icon-App-20x20@2x.png", "20x20", "2x", "iphone", 40),
    ("Icon-App-20x20@2x.png", "20x20", "2x", "ipad", 40),
    ("Icon-App-20x20@3x.png", "20x20", "3x", "iphone", 60),
    ("Icon-App-29x29@1x.png", "29x29", "1x", "iphone", 29),
    ("Icon-App-29x29@1x.png", "29x29", "1x", "ipad", 29),
    ("Icon-App-29x29@2x.png", "29x29", "2x", "iphone", 58),
    ("Icon-App-29x29@2x.png", "29x29", "2x", "ipad", 58),
    ("Icon-App-29x29@3x.png", "29x29", "3x", "iphone", 87),
    ("Icon-App-40x40@1x.png", "40x40", "1x", "ipad", 40),
    ("Icon-App-40x40@2x.png", "40x40", "2x", "iphone", 80),
    ("Icon-App-40x40@2x.png", "40x40", "2x", "ipad", 80),
    ("Icon-App-40x40@3x.png", "40x40", "3x", "iphone", 120),
    ("Icon-App-60x60@2x.png", "60x60", "2x", "iphone", 120),
    ("Icon-App-60x60@3x.png", "60x60", "3x", "iphone", 180),
    ("Icon-App-76x76@1x.png", "76x76", "1x", "ipad", 76),
    ("Icon-App-76x76@2x.png", "76x76", "2x", "ipad", 152),
    ("Icon-App-83.5x83.5@2x.png", "83.5x83.5", "2x", "ipad", 167),
    ("Icon-1024.png", "1024x1024", "1x", "ios-marketing", 1024),
]


def run(*args, **kwargs):
    print("+", " ".join(str(a) for a in args), flush=True)
    subprocess.run([str(a) for a in args], check=True, **kwargs)


# Динамические библиотеки, которые приложению положено грузить: libSystem и публичные фреймворки.
# Всё прочее из /usr/lib — приватные библиотеки (libhvf.dylib из SDK 18.4+, см. ios/deps.sh),
# которых на старых iOS нет: dyld уронил бы приложение при запуске
ALLOWED_USRLIB = {"libSystem.B.dylib", "libz.1.dylib", "libobjc.A.dylib", "libc++.1.dylib", "libc++abi.dylib"}


def check_dylibs(exe):
    """LC_LOAD_DYLIB исполняемого файла — только libSystem, libc++, libobjc и фреймворки."""
    import struct
    data = exe.read_bytes()
    magic = struct.unpack_from("<I", data, 0)[0]
    if magic != 0xFEEDFACF:
        sys.exit(f"{exe}: не 64-битный Mach-O (magic {magic:#x})")
    ncmds = struct.unpack_from("<I", data, 16)[0]
    off, loaded = 32, []
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", data, off)
        if cmd in (0xC, 0x20, 0x80000018, 0x8000001F, 0x80000023):  # LOAD / LAZY / WEAK / REEXPORT / UPWARD
            name = data[off + 24:off + size].split(b"\0", 1)[0].decode()
            loaded.append(name)
        off += size
    print("загружаемые dylib:", *loaded, sep="\n  ")
    bad = [n for n in loaded
           if not (n.startswith("/System/Library/Frameworks/")
                   or n.rsplit("/", 1)[-1] in ALLOWED_USRLIB)]
    if bad:
        sys.exit(f"{exe}: сторонние/приватные библиотеки: {', '.join(bad)}")


def port_name():
    text = (ROOT / "port/include/port/brand.h").read_text(encoding="utf-8")
    m = re.search(r'#define MEDECOMP_PORT_NAME "(.+)"', text)
    if not m:
        sys.exit("нет MEDECOMP_PORT_NAME в port/include/port/brand.h")
    return m.group(1)


def flatten(src, work):
    """Иконка приложения не должна содержать альфа-канал: png → jpeg → png (sips)."""
    jpg = work / "icon.jpg"
    out = work / "icon-flat.png"
    run("sips", "-s", "format", "jpeg", "-s", "formatOptions", "best", src, "--out", jpg,
        stdout=subprocess.DEVNULL)
    run("sips", "-s", "format", "png", jpg, "--out", out, stdout=subprocess.DEVNULL)
    return out


def make_icons(source, assets):
    appicon = assets / "AppIcon.appiconset"
    appicon.mkdir(parents=True)
    flat = flatten(source, assets.parent)
    images = []
    for name, size, scale, idiom, px in ICONS:
        dst = appicon / name
        if not dst.exists():
            run("sips", "-z", px, px, flat, "--out", dst, stdout=subprocess.DEVNULL)
        images.append({"size": size, "idiom": idiom, "filename": name, "scale": scale})
    (appicon / "Contents.json").write_text(
        json.dumps({"images": images, "info": {"version": 1, "author": "glassline"}}, indent=2),
        encoding="utf-8")


def resources(app, sysroot, build):
    branding = app / "branding"
    shutil.copytree(ROOT / "port/branding", branding, dirs_exist_ok=True)
    for junk in ("README.md", "app-icon.ico"):
        (branding / junk).unlink(missing_ok=True)
    config = app / "config"
    shutil.copytree(ROOT / "config/achievements", config / "achievements", dirs_exist_ok=True)
    for name in ("string_overrides.tsv", "strings_ru.tsv"):
        shutil.copy2(ROOT / "config" / name, config / name)
    fonts = app / "fonts"
    fonts.mkdir(exist_ok=True)
    for ttf in sorted((sysroot / "share/fonts").glob("*")):
        shutil.copy2(ttf, fonts / ttf.name)
    shutil.copy2(sysroot / "cacert.pem", app / "cacert.pem")
    licenses = app / "licenses"
    if (sysroot / "licenses").is_dir():
        shutil.copytree(sysroot / "licenses", licenses, dirs_exist_ok=True)
    for text in sorted((build / "lib").glob("*-LICENSE.txt")):
        licenses.mkdir(exist_ok=True)
        shutil.copy2(text, licenses / text.name)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--build", required=True, help="каталог cmake-сборки (build/ios/port)")
    ap.add_argument("--sysroot", help="sysroot зависимостей (по умолчанию build/ios/sysroot)")
    ap.add_argument("--version", default="dev")
    ap.add_argument("--out", help="куда положить .ipa (по умолчанию рядом со сборкой)")
    ap.add_argument("--sim", action="store_true",
                    help="сборка для симулятора: без подписи и без .ipa, остаётся каталог .app")
    args = ap.parse_args()

    build = Path(args.build).resolve()
    # Симулятору — свой sysroot (ios/deps.sh iphonesimulator x86_64)
    sysroot = (Path(args.sysroot).resolve() if args.sysroot
               else build.parent / ("sysroot-sim" if args.sim else "sysroot"))
    name = port_name()
    exe = build / "medecomp"
    if not exe.is_file():
        sys.exit(f"нет {exe}: сначала cmake --build")
    if not (sysroot / "cacert.pem").is_file():
        sys.exit(f"нет {sysroot}/cacert.pem: ios/deps.sh")

    # Абсолютный путь: zip запускается из каталога сборки (cwd=stage), относительный промахнулся бы
    out = (Path(args.out) if args.out else build / f"{name.lower()}-ios-arm64-{args.version}-unsigned.ipa")
    out = out.resolve()
    stage = build / "ios-app"
    shutil.rmtree(stage, ignore_errors=True)
    app = stage / "Payload" / f"{name}.app"
    app.mkdir(parents=True)

    shutil.copy2(exe, app / name)
    check_dylibs(app / name)
    resources(app, sysroot, build)

    # Экран запуска и иконки
    run("xcrun", "ibtool", "--compile", app / "LaunchScreen.storyboardc",
        ROOT / "ios/LaunchScreen.storyboard", "--target-device", "iphone", "--target-device", "ipad",
        "--minimum-deployment-target", MIN_OS, stdout=subprocess.DEVNULL)
    assets = stage / "Assets.xcassets"
    make_icons(ROOT / "port/branding/app-icon-512.png", assets)
    partial = stage / "actool-info.plist"
    run("xcrun", "actool", assets, "--compile", app, "--platform",
        "iphonesimulator" if args.sim else "iphoneos",
        "--minimum-deployment-target", MIN_OS, "--target-device", "iphone", "--target-device", "ipad",
        "--app-icon", "AppIcon", "--output-partial-info-plist", partial, stdout=subprocess.DEVNULL)

    # Info.plist: шаблон + цифры версии + ключи иконок из actool
    version = args.version
    digits = re.sub(r"[^0-9.]", "", version).strip(".")
    template = string.Template((ROOT / "ios/Info.plist.in").read_text(encoding="utf-8"))
    info = app / "Info.plist"
    info.write_text(template.substitute(name=name, bundleid=BUNDLE_ID, version=version,
                                        build=digits or str(int(time.time())), minos=MIN_OS),
                    encoding="utf-8")
    with open(info, "rb") as f:
        data = plistlib.load(f)
    with open(partial, "rb") as f:
        data.update(plistlib.load(f))
    if args.sim:
        # x86_64-симулятор отказался бы ставить приложение с требованием arm64
        data.pop("UIRequiredDeviceCapabilities", None)
    with open(info, "wb") as f:
        plistlib.dump(data, f)

    # Ad-hoc подпись: Mach-O должен быть валидным до переподписи в Sideloadly/AltStore;
    # симулятору на Intel она не нужна, но arm64-хост без неё приложение не запустил бы
    run("xcrun", "codesign", "--force", "--sign", "-", "--timestamp=none", app)

    status = build / "gen/port-status.json"
    if args.sim:
        # Каталог .app остаётся на месте для simctl install
        if status.is_file():
            shutil.copy2(status, build / "port-status.json")
        print(f"-> {app} (симулятор)")
        return

    out.parent.mkdir(parents=True, exist_ok=True)
    out.unlink(missing_ok=True)
    run("zip", "-qry", out, "Payload", cwd=stage)
    if status.is_file():
        shutil.copy2(status, out.parent / "port-status.json")
    size = out.stat().st_size / 1e6
    print(f"-> {out} ({size:.1f} МБ, не подписан)")


if __name__ == "__main__":
    main()
