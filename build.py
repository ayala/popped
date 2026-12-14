#!/usr/bin/env python3
"""Compile and package Popped for Alfred on macOS."""
import argparse
import json
import plistlib
from pathlib import Path
import re
import subprocess
import tempfile
from uuid import NAMESPACE_DNS, uuid5
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

from poster_ui import MOVIE_FEEDS, RUN_SCRIPT, UI_PACKAGE, keyboard_actions, ui_definition

ROOT = Path(__file__).resolve().parent
SOURCES = ROOT / "Sources"
SCRIPTS = ROOT / "Scripts"
BUNDLE = "local.alfred.popped"
LUCIDE_ASSETS = ("search.png", "film.svg", "tv.svg", "history.svg", "save.svg", "user.svg", "clock.svg",
                 "film-selected.svg", "tv-selected.svg", "history-selected.svg", "film-season.svg",
                 *(f"{icon}.svg" for _, _, icon in MOVIE_FEEDS))
FORMAT_ASSETS = ("source-play.svg", "source-download.svg", "source-cancel.svg", *(f"Formats/{name}.png" for name in (
    "4k", "atmos", "blu-ray", "dvd", "dolby-vision", "dts", "dts-x",
    "hdr", "hdr10", "hdr10-plus", "imax-enhanced", "thx", "truehd",
    "1440p", "1080p", "720p", "480p", "360p", "web-dl", "sdr", "web-rip", "cam", "telesync", "unknown",
    "hdtv", "576p", "hlg", "bd-rip", "remux",
)))
PROGRAM = ("Models.swift", "StreamPresentation.swift", "StreamQualityArtwork.swift", "StreamMetadataArtwork.swift", "EpisodeStillArtwork.swift", "Services.swift", "Nuvio.swift", "Workflow.swift", "MovieHero.swift", "PosterArtwork.swift",
           "BrowserKeyboard.swift", "BrowseMenuArtwork.swift", "SourceDownload.swift", "PosterBrowser.swift", "main.swift")


def uid(key):
    return str(uuid5(NAMESPACE_DNS, f"{BUNDLE}/{key}")).upper()


def field(name, label, description, default, placeholder, *, required=False):
    return {
        "variable": name,
        "label": label,
        "type": "textfield",
        "description": description,
        "config": {"default": default, "placeholder": placeholder, "required": required, "trim": True},
    }


def workflow():
    readme = re.sub(r"(?m)^.* <!-- GitHub preview -->\n\n", "", (ROOT / "README.md").read_text())
    readme = re.sub(r"<br\s*/?>[ \t]*\n", "\n\n", readme, flags=re.IGNORECASE)
    specs = [
        # A new object ID keeps Alfred's customization migration from restoring the old keyword.
        ("popped-keyword", "input.keyword", 1, {
            "keyword": "popped", "text": "Popped", "subtext": "Browse and search movie and series posters",
            "argumenttype": 1, "withspace": True,
        }, 55, 62),
        ("browser", "userinterface.alfredui", 1, {
            "path": UI_PACKAGE, "launchmode": 0, "stackview": False,
        }, 255, 62),
    ]
    return {
        "name": "Popped", "bundleid": BUNDLE, "version": "1.0.3", "category": "Entertainment",
        "description": "Browse movie and series posters, choose episodes, and play streams inside a native Alfred UI.",
        "createdby": "Emilio Ayala", "disabled": False, "readme": readme,
        "userconfigurationconfig": [
            {
                "variable": "default_media_type", "label": "Start In", "type": "popupbutton",
                "config": {"default": "movie", "pairs": [["Movies", "movie"], ["Series", "series"]]},
            },
            field("addon_manifest", "Stremio Add-on Manifest",
                  "Manifest URL for direct streams.",
                  "", "https://your-addon.example/manifest.json"),
            field("nuvio_repository", "Nuvio Repository",
                  "HTTPS manifest URL or “sample”.",
                  "", "https://example.com/manifest.json"),
            field("nuvio_provider_ids", "Nuvio Provider IDs",
                  "Blank uses the first enabled provider.",
                  "", "Comma-separated IDs"),
            field("nuvio_hosts", "Nuvio Provider Hosts",
                  "Extra HTTPS hosts.",
                  "", "Comma-separated hostnames"),
            field("nuvio_real_debrid_key", "Real-Debrid API Key",
                  "", "", "Optional · All-in-One Torrentio"),
            field("media_player", "Default Media Player", "App name or path.",
                  "IINA", "IINA"),
            field("alternate_player", "Alternate Media Player", "⌘↩ opens here. Blank disables.",
                  "VLC", "VLC"),
            field("tmdb_read_token", "TMDB API Key",
                  "Required for Details artwork and additional browse lists.",
                  "", "Paste your TMDB key or token", required=True),
            {
                "variable": "search_icon", "label": "Search field icon", "type": "popupbutton",
                "config": {"default": "magnifying_glass", "pairs": [
                    ["Magnifying Glass", "magnifying_glass"], ["Kernel", "kernel"],
                ]},
            },
            {
                "variable": "selection_sound", "label": "Selection Sound", "type": "popupbutton",
                "config": {"default": "off", "pairs": [["Off", "off"], ["On", "on"]]},
            },
        ],
        "objects": [{"uid": uid(key), "type": f"alfred.workflow.{kind}", "version": version, "config": config}
                    for key, kind, version, config, _, _ in specs],
        "uidata": {uid(key): {"xpos": x, "ypos": y} for key, _, _, _, x, y in specs},
        "connections": {uid("popped-keyword"): [
            {"destinationuid": uid("browser"), "modifiers": 0, "modifiersubtext": "", "vitoclose": False},
        ]},
    }


def compile_program(output, arch, main=None):
    sources = [SOURCES / name for name in PROGRAM[:-1]] + [main or SOURCES / PROGRAM[-1]]
    subprocess.run(["swiftc", "-O", "-target", f"{arch}-apple-macos13.0",
                    *sources, "-o", output], check=True)


def build(output, stock_macos=True):
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".popped-build-", dir=output.parent) as directory:
        temp = Path(directory)
        if not stock_macos:
            architectures = ("arm64", "x86_64")
            slices = [temp / arch for arch in architectures]
            for arch, binary in zip(architectures, slices):
                compile_program(binary, arch)
            executable = temp / "popped"
            subprocess.run(["/usr/bin/lipo", "-create", *slices, "-output", executable], check=True)
            subprocess.run(["/usr/bin/codesign", "--force", "--identifier", "local.alfred.popped",
                            "--sign", "-", executable], check=True)
        icon = ROOT / "Assets" / "icon.png"
        placeholder = temp / "poster-placeholder.png"
        search_kernel = temp / "search-kernel.png"
        subprocess.run(["swift", SOURCES / "Icon.swift", placeholder], check=True)
        subprocess.run(["/usr/bin/sips", "-Z", "128", icon, "--out", search_kernel],
                       check=True, stdout=subprocess.DEVNULL)

        staged = temp / output.name
        with ZipFile(staged, "w", ZIP_DEFLATED) as package:
            info = workflow()
            layout = ui_definition(BUNDLE, stock_macos=stock_macos)
            if stock_macos:
                info["userconfigurationconfig"] = [
                    field for field in info["userconfigurationconfig"] if not field["variable"].startswith("nuvio_")
                ]
                layout["variablesconfig"] = {
                    key: value for key, value in layout["variablesconfig"].items() if not key.startswith("nuvio_")
                }
            if stock_macos:
                modules = ("Platform", "Catalog", "Artwork", "Layout", "Details", "Streams",
                           "SearchCaret", "Downloads", "Controller")
                package.writestr(f"{UI_PACKAGE}/popped.js", "\n\n".join(
                    (SCRIPTS / "Stock" / f"{module}.js").read_text() for module in modules
                ))
            else:
                package.write(executable, executable.name)
            package.writestr("info.plist", plistlib.dumps(info, sort_keys=False))
            package.write(icon, icon.name)
            package.writestr(f"{UI_PACKAGE}/ui.json", json.dumps(layout, ensure_ascii=False, indent=2))
            package.writestr(f"{UI_PACKAGE}/keyboard.json", json.dumps(keyboard_actions(stock_macos), ensure_ascii=False))
            launcher = ZipInfo(f"{UI_PACKAGE}/run")
            launcher.create_system = 3
            launcher.external_attr = 0o100755 << 16
            entry = RUN_SCRIPT
            if stock_macos:
                entry = ('#!/bin/zsh -f\nexport POPPED_ALFRED_PID="$PPID"\n'
                         '# Settled episode previews only need the asynchronous callback.\n'
                         'if [[ "$1" == ui && "$2" == episode-rail-begin && "$4" == *"#select/"* ]]; then\n'
                         '    print -r -- "{}"\n    exit 0\nfi\n'
                         'exec /usr/bin/osascript -l JavaScript "${0:A:h}/popped.js" "${0:A:h}" "$@"\n')
            package.writestr(launcher, entry, compress_type=ZIP_DEFLATED)
            for asset in (*LUCIDE_ASSETS, *FORMAT_ASSETS):
                package.write(ROOT / "Assets" / asset, f"{UI_PACKAGE}/{asset}")
            if stock_macos:
                for asset in ("tv",
                              *(name for _, _, name in MOVIE_FEEDS)):
                    svg = (ROOT / "Assets" / (asset + ".svg")).read_text()
                    dark_svg = re.sub(r'((?:fill|stroke)=")(?:#ffffff|#afafaf|#8d8d8d|white)(")', r'\g<1>#20242A\2', svg,
                                      flags=re.IGNORECASE)
                    package.writestr(f"{UI_PACKAGE}/{asset}-dark.svg", dark_svg)
            package.write(ROOT / "Assets" / "lucide-license.txt", f"{UI_PACKAGE}/lucide-license.txt")
            for asset in ("selection-tick.wav", "episode-selection-tick.wav"):
                package.write(ROOT / "Assets" / asset, f"{UI_PACKAGE}/{asset}")
            if not stock_macos:
                for asset in ("NuvioDemo/manifest.json", "NuvioDemo/providers/sample.js"):
                    package.write(ROOT / "Assets" / asset, f"{UI_PACKAGE}/{asset}")
            package.write(ROOT / "episode-rail.html", f"{UI_PACKAGE}/episode-rail.html")
            package.write(ROOT / "Assets" / "back-chevron.svg", f"{UI_PACKAGE}/back-chevron.svg")
            package.write(ROOT / "Assets" / "episode-watched.svg", f"{UI_PACKAGE}/episode-watched.svg")
            package.write(placeholder, f"{UI_PACKAGE}/{placeholder.name}")
            package.write(search_kernel, f"{UI_PACKAGE}/{search_kernel.name}")
        staged.replace(output)
    print(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", nargs="?", type=Path, default=ROOT / "Popped.alfredworkflow")
    edition = parser.add_mutually_exclusive_group()
    edition.add_argument("--stock-macos", action="store_true", help="Build the script-only release (default).")
    edition.add_argument("--compiled", action="store_true", help="Build the legacy compiled workflow.")
    options = parser.parse_args()
    build(options.output.resolve(), stock_macos=not options.compiled)
