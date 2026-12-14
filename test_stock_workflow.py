#!/usr/bin/env python3
"""Verify the stock-macOS Popped installer and its Stremio routes."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from tempfile import TemporaryDirectory
from time import monotonic, sleep
from zipfile import ZipFile
import json
import os
import plistlib
import subprocess
import struct
import sys

from test_workflow import (
    ADDON, DOWNLOAD_BYTES, DOWNLOAD_SOURCE_ID, EPISODES, MARKER, MOVIE, RICH_SOURCE_ID,
    SERIES, TMDB_TOKEN, card_arg, fixture_server, ui_ids,
)

def unpack(package, path):
    with ZipFile(package) as workflow:
        assert workflow.testzip() is None
        assert all(not name.startswith("popped") and "nuvio" not in name.lower() for name in workflow.namelist())
        config = plistlib.loads(workflow.read("info.plist"))
        assert "<br>" not in config["readme"] and "<kbd>" in config["readme"]
        assert "Focus search from anywhere\n\n<kbd>" in config["readme"]
        assert all(not item["variable"].startswith("nuvio_") for item in config["userconfigurationconfig"])
        assert all(workflow.read(name)[:4] not in (
            b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca", b"\xfe\xed\xfa\xcf", b"\xcf\xfa\xed\xfe",
        ) for name in workflow.namelist())
    subprocess.run(["/usr/bin/ditto", "-x", "-k", package, path], check=True)
    return path / "Popped.alfredui"


class Alfred:
    def __init__(self, entry, scratch, **config):
        self.entry = entry / "run"
        self.env = os.environ | {
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "DEVELOPER_DIR": str(scratch / "no-developer-tools"),
            "alfred_workflow_data": str(scratch / "data"),
            "alfred_workflow_cache": str(scratch / "cache"),
            "addon_manifest": "",
            "tmdb_read_token": "",
        } | config

    def ui(self, *fields):
        result = subprocess.run([self.entry, "ui", *fields], capture_output=True, text=True,
                                env=self.env, check=True, timeout=18)
        assert not result.stderr, result.stderr
        assert MARKER not in result.stdout and TMDB_TOKEN not in result.stdout
        return json.loads(result.stdout)

    def request(self, session, scope, *fields):
        self.ui("begin", session, scope, *fields)
        return self.ui("load", session, scope, *fields)


def install_fixture(directory, origin, light=False):
    source = directory / "popped.js"
    script = source.read_text()
    script = script.replace(
        "const lightAppearance = unwrap($.NSUserDefaults.standardUserDefaults.stringForKey('AppleInterfaceStyle')) !== 'Dark';",
        "const lightAppearance = " + ("true" if light else "false") + ";")
    script = script.replace("https://v3-cinemeta.strem.io", origin)
    script = script.replace("https://api.themoviedb.org/3", origin + "/tmdb")
    script = script.replace("https://image.tmdb.org/t/p/", origin + "/t/p/")
    script = script.replace("https://images.metahub.space", origin)
    script = script.replace("const downloads = home + '/Downloads';", "const downloads = dataRoot + '/Downloads';")
    script = script.replace("function localAction(url, player) {", "function realLocalAction(url, player) {")
    script = script.replace("function catalogImage(url, kind) {", f"""function catalogImage(url, kind) {{
    if (typeof url === 'string' && url.startsWith({json.dumps(origin + '/')})) return url;""")
    script += """
function localAction(url, player) {
    write(dataRoot + '/player.json', JSON.stringify([url, player]));
}
"""
    source.write_text(script)


def download_check(alfred, session, rows, scratch):
    first, playlist, slow = rows
    assert first["sourceUID"] and playlist["sourceUID"] and slow["sourceUID"]

    def start(row):
        response = alfred.ui("download-start", session, row["copy"], row["sourceUID"])
        assert response["pulse"]["interval"] > 0
        return response["variables"]["downloadJob"]

    def stream_job(row, job, pool):
        return pool.submit(alfred.ui, "download", session, row["copy"], row["streamFilename.text"], job)

    def wait_progress(row):
        revision = ""
        deadline = monotonic() + 8
        while monotonic() < deadline:
            update = alfred.ui("download-progress", session, revision)
            if not update:
                sleep(.05)
                continue
            revision = update["variables"]["downloadRevision"]
            streams = ui_ids(update)["streams"]
            assert "select" not in streams
            updated = streams["data"]["modify"]["replace"]
            assert updated["autoselect"] is False
            node = updated["srcmap"][row["sourceUID"]]
            assert node["streamAccent.background"] == row["streamAccent.background"]
            if node["streamDownloadState.text"]:
                assert Path(node["streamDownloadFill.image"]["src"]).is_file()
                assert node["streamDownloadButton.tooltip"] == "Cancel download"
                return revision
            sleep(.05)
        raise AssertionError("No live download progress was visible")

    with ThreadPoolExecutor() as threads:
        first_job = stream_job(first, start(first), threads)
        first_revision = wait_progress(first)
        first_job.result(timeout=12)
        clean = alfred.ui("download-progress", session, first_revision)
        cleared = ui_ids(clean)["streams"]["data"]["modify"]["replace"]["srcmap"][first["sourceUID"]]
        assert cleared["streamDownloadFill.image"] is None
        assert cleared["streamAccent.background"] == first["streamAccent.background"]
        alfred.ui("download", session, first["copy"], first["streamFilename.text"], start(first))
        alfred.ui("download", session, playlist["copy"], playlist["streamFilename.text"], start(playlist))
        cancel_job = stream_job(slow, start(slow), threads)
        wait_progress(slow)
        response = alfred.ui("download-toggle", session, slow["copy"], slow["sourceUID"])
        assert response["variables"]["downloadJob"] == ""
        cancel_job.result(timeout=12)
    folder = scratch / "data" / "Downloads"
    assert sorted(path.name for path in folder.iterdir()) == ["Fixture video (2).mkv", "Fixture video.mkv"]
    assert all(path.read_bytes() == DOWNLOAD_BYTES for path in folder.iterdir())


def verify(package):
    with TemporaryDirectory(prefix="popped-stock-verification-") as temp:
        root = Path(temp)
        public = unpack(package, root / "public")
        app = Alfred(public, root / "live")
        initial = app.ui("init", "")
        session = initial["variables"]["session"]
        search = app.request(session, "catalog", "Charade", "movie", "0", "reset", "1")
        rows = json.loads(search["variables"]["cards"])
        assert any(row["media"]["name"] == "Charade" and Path(row["artwork"]).is_file() for row in rows)
        started = monotonic()
        app.ui("init", "")
        print(f"Stock workflow preload returned in {monotonic() - started:.2f}s.")
        print("PASS launcher uses stock macOS tools; live Cinemeta search and artwork")

        with fixture_server() as (origin, requests):
            scratch = root / "scratch"
            fixture = unpack(package, root / "fixture")
            install_fixture(fixture, origin)
            app = Alfred(fixture, scratch, addon_manifest=origin + ADDON + "/manifest.json?ticket=" + MARKER,
                         tmdb_read_token=TMDB_TOKEN)
            initial = app.ui("init", "")
            session = initial["variables"]["session"]
            first = app.request(session, "catalog", "", "movie", "0", "launch", "1")
            assert first["pulse"]["interval"] > 0
            app.ui("launch-poster-fetch", session)
            progress = app.ui("launch-poster-progress", session, "0")
            assert progress["pulse"]["interval"] == 0
            assert any(item.get("image") for item in ui_ids(progress).values())
            warmed = app.ui("init", "")
            assert ui_ids(warmed)["posterSpinner"]["hidden"] is True
            sample_art = next(card for card in json.loads(progress["variables"]["cards"]) if card.get("artwork"))
            menu_args = (session, "movie", "", "1", "0", json.dumps([sample_art] * 12))
            runtime = fixture / "popped.js"
            dark_runtime = runtime.read_text()
            try:
                runtime.write_text(dark_runtime.replace("const lightAppearance = false;", "const lightAppearance = true;"))
                for command, panel in [("category-open", "categoryMenu"), ("movie-feed-open", "movieFeedMenu")]:
                    light_menu = ui_ids(app.ui(command, *menu_args))
                    assert light_menu[panel]["background"] == "#F1ECE7"
                    assert light_menu["searchIcon"]["image"] == {"type": "file", "src": "search.png", "size": {"width": 21}}
                    assert Path(light_menu[panel + "Frost"]["image"]["src"]).name.startswith("stock-menu-light-")
            finally:
                runtime.write_text(dark_runtime)
            menu = app.ui("category-open", *menu_args)
            assert ui_ids(menu)["categoryOverlay"]["hidden"] is False
            assert ui_ids(menu)["categoryLabel-series"]["colour"] == "#F4F4F4"
            assert menu["variables"]["categoryMenuIconSuffix"] == ""
            lists = app.ui("movie-feed-open", *menu_args)
            for response, panel in [(menu, "categoryMenu"), (lists, "movieFeedMenu")]:
                ids = ui_ids(response)
                assert ids[panel] == {"background": "#35353BF2", "border": {"colour": "#FFFFFF26", "width": 1}}
                assert ids["searchIcon"]["image"] == {"type": "file", "src": "search.png", "size": {"width": 21}}
                assert ids["posterTile0"]["border"]["colour"] == {"light": "#FF5700", "dark": "#FFFFFFCC"}
                frost = Path(ids[panel + "Frost"]["image"]["src"])
                assert frost.is_file() and frost.name.startswith("stock-menu-") and "light-" not in frost.name
            feed = app.request(session, "movie-feed", "now_playing", "1", "movie", "")
            assert ui_ids(feed)["section"]["text"] == "Now Playing"
            assert feed["variables"]["gridCount"] == "12"
            next_page = app.request(session, "catalog", "", "movie", "0", "next", "1")
            assert next_page["variables"]["page"] == "1"
            series_feed = app.request(session, "movie-feed", "top_rated", "1", "series", "")
            assert series_feed["variables"]["gridCount"] == "12"
            print("PASS progressive cold launch, warm launch, frosted picker, and TMDB movie and series paging")
            assert ui_ids(initial)["section"]["font"]["size"] == 21
            sizes = [initial["window"]["resize"]]
            for current, direction, heading_size in [("1", "-1", 20), ("1", "1", 23), ("2", "1", 25)]:
                result = app.request(session, "zoom-catalog", "Charade", "movie", "0", direction, current, "0")
                sizes.append(result["window"]["resize"])
                assert ui_ids(result)["section"]["font"]["size"] == heading_size
                assert result["replace"]["ids"]["posters"]["cols"] == 6
            assert len({shape["width"] for shape in sizes}) == 4
            assert len({shape["height"] for shape in sizes}) == 4
            film = card_arg({"media": MOVIE})
            began = app.ui("begin", session, "title", film, "0", "0", "0")
            assert ui_ids(began)["movieTitle"] == {"text": "", "hidden": True}
            assert ui_ids(began)["detailBack"]["constraints"]["insets"] == {"top": 12, "left": 12}
            frame = ui_ids(began)["moviePoster"]["constraints"]
            assert frame["position"] == "top" and frame["stretch"] == "horizontal"
            assert frame["size"]["height"] == sizes[1]["height"] // 3 * 3
            loaded = app.request(session, "title", film, "0", "0", "1")
            rows = ui_ids(loaded)["streams"]["data"]["src"]
            assert rows, (ui_ids(loaded).get("status"), [key.split("?")[0] for key in requests])
            art = ui_ids(app.ui("movie-artwork", session, film, "0", "0", "1"))
            assert Path(art["detailBackFrost"]["image"]["src"]).name.startswith("stock-back-frost-")
            poster = Path(art["moviePoster"]["image"]["src"])
            assert poster.is_file()
            assert art["movieRatings"]["hidden"] is False
            assert art["movieTitle"]["hidden"] is True
            logo = Path(art["movieLogo"]["image"]["src"])
            assert logo.is_file()
            if poster.name.startswith("stock-artwork-fade-"):
                for image, expected_frames, duration in ((poster, 5, 50), (logo, 7, 60)):
                    data = image.read_bytes()
                    frames, plays = struct.unpack_from(">II", data, data.index(b"acTL") + 4)
                    assert frames == expected_frames and plays == 1
                    offset = 8
                    timings = []
                    while offset < len(data):
                        length, kind = struct.unpack_from(">I4s", data, offset)
                        if kind == b"fcTL":
                            timings.append(struct.unpack_from(">HH", data, offset + 28))
                        offset += length + 12
                    assert timings == [(duration, 1000)] * frames
            else:
                assert not logo.name.startswith("stock-artwork-fade-")
            row = rows[0]
            assert row["streamQualityArtwork.image"], row
            assert app.ui("play", session, row["play"]) == {"finish": {}}
            player = json.loads((scratch / "data/player.json").read_text())
            assert player[0].startswith("https://") and player[1] == "IINA"
            history = json.loads((scratch / "data/history.json").read_text())
            assert history["recent"][0]["media"]["id"] == MOVIE["id"]
            series = card_arg({"media": SERIES})
            series_begin = app.ui("begin", session, "title", series, "0", "0", "1")
            assert ui_ids(series_begin)["detailBack"]["constraints"]["insets"] == {"top": 12, "left": 12}
            season = app.ui("load", session, "title", series, "0", "0", "1")
            assert season["variables"]["seasonNumber"] == "1", season
            assert Path(ui_ids(season)["detailBackFrost"]["image"]["src"]).is_file()
            entry = season["variables"]["requestedEpisode"]
            assert json.loads(entry)["id"] == EPISODES[0]["id"]
            rail = ui_ids(season)["liveEpisodeRail"]["src"]
            assert Path(rail).is_file()
            assert ui_ids(season)["seriesPreviewLogo"]["image"] is None
            location = Path(rail).as_uri() + "#ready/0/1"
            revealed = app.ui("episode-rail-begin", session, location, series, entry, "1", "12", "0", "preview", "true")
            assert ui_ids(revealed)["detail"]["opacity"] == 1
            assert ui_ids(revealed)["seriesPreviewLogo"]["image"]
            preview = app.ui("episode-rail-load", session, location, series, entry, "1")
            assert ui_ids(preview)["episodePreviewTitle"]["text"] == EPISODES[0]["name"]
            identities = ui_ids(season) | ui_ids(revealed) | ui_ids(preview)
            assert Path(identities["seriesPreviewWash"]["image"]["src"]).is_file()
            thumb = ui_ids(preview)["episodeThumb"]
            assert thumb["resize"] == "fit"
            assert Path(thumb["image"]["src"]).name.startswith("stock-series-still-")
            assert Path(thumb["image"]["src"]).is_file()
            series_logo = Path(identities["seriesPreviewLogo"]["image"]["src"])
            assert series_logo.is_file()
            if logo.name.startswith("stock-artwork-fade-"):
                series_logo_data = series_logo.read_bytes()
                first_frame = series_logo_data.index(b"fcTL") + 4
                assert struct.unpack_from(">HH", series_logo_data, first_frame + 20) == (60, 1000)
                assert struct.unpack_from(">II", series_logo_data, series_logo_data.index(b"acTL") + 4) == (7, 1)
            else:
                assert not series_logo.name.startswith("stock-artwork-fade-")
            assert Path(identities["seriesStudioLogo"]["image"]["src"]).name.startswith("stock-white-logo-")
            selection = Path(rail).as_uri() + "#select/1/3"
            assert app.ui("episode-rail-begin", session, selection, series, entry, "1") == {}
            changed = app.ui("episode-rail-load", session, selection, series, entry, "1")
            assert ui_ids(changed)["episodePreviewTitle"]["text"] == EPISODES[1]["name"]
            assert changed["variables"]["activeEpisodeUID"] == EPISODES[1]["id"]
            assert app.ui("episode-rail-load", session, Path(rail).as_uri() + "#select/0/2", series, entry, "1") == {}
            opening_sources = Path(rail).as_uri() + "#open-sources/0/4"
            with ThreadPoolExecutor(max_workers=1) as thread:
                # Exercise the asynchronous callback arriving before the reveal.
                episode_sources = thread.submit(app.ui, "episode-rail-load", session, opening_sources,
                                                series, entry, "1")
                sleep(.12)
                source_reveal = app.ui("episode-rail-begin", session, opening_sources, series, entry, "1")
                assert ui_ids(source_reveal)["streamPanel"]["constraints"]["insets"]["top"] == 68
                assert ui_ids(episode_sources.result(timeout=10))["streams"]["data"]["src"]
            assert ui_ids(app.ui("mark", session, entry, series, "1"))
            assert EPISODES[0]["id"] in json.loads((scratch / "data/history.json").read_text())["watched"]
            still = preview["variables"]["episodeStillPath"]
            seasons = season["variables"]["seasons"]
            menu = ui_ids(app.ui("season-menu", session, seasons, "1", "1", still, "preview"))
            assert Path(menu["seasonMenuFrost"]["image"]["src"]).name.startswith("stock-season-frost-v4-")
            menu = ui_ids(app.ui("season-menu", session, seasons, "1", "1", still, "streams"))
            assert menu["seasonMenuFrost"] == {"background": "#484848", "image": None}

            change_args = (series, seasons, "1", "1")
            changing = app.ui("begin", session, "cycle-season", *change_args)
            assert ui_ids(changing) == {"seasonOverlay": {"hidden": True}}
            assert changing["variables"]["seasonCycleNumber"] == "2"
            switched = app.ui("load", session, "cycle-season", *change_args)
            switched_ids = ui_ids(switched)
            assert switched["variables"]["seasonNumber"] == "2"
            assert switched_ids["liveEpisodeRail"]["opacity"] == 1
            assert switched_ids["episodePreviewTitle"]["text"] == EPISODES[3]["name"]
            page = Path(switched_ids["liveEpisodeRail"]["src"]).as_uri() + "#ready/0/1"
            args = (page, series, switched["variables"]["requestedEpisode"], "2")
            assert app.ui("episode-rail-begin", session, *args) == {}
            assert app.ui("episode-rail-load", session, *args) == {}

            older = (series, seasons, "2", "-1")
            latest = (series, seasons, "1", "1")
            app.ui("begin", session, "cycle-season", *older)
            app.ui("begin", session, "cycle-season", *latest)
            assert app.ui("load", session, "cycle-season", *older) == {}
            assert app.ui("load", session, "cycle-season", *latest)["variables"]["seasonNumber"] == "2"
            print("PASS season menu uses the visible panel and season cycling keeps the rail visible")
            print("PASS zoom geometry, textless art and logo, Stremio handoff, episodes, and watch history")
            rich = card_arg({"media": {"id": RICH_SOURCE_ID, "name": "Rich", "type": "movie"}})
            source = app.request(session, "title", rich, "0", "0", "1")
            rich_rows = ui_ids(source)["streams"]["data"]["src"]
            assert len(rich_rows) >= 10
            for row in rich_rows:
                for key, width, height in (("streamQualityArtwork.image", 684, 40),
                                           ("streamMetadataArtwork.image", 780, 34)):
                    if row[key]:
                        header = Path(row[key]["src"]).read_bytes()[:24]
                        assert struct.unpack(">II", header[16:24]) == (width, height)
            overflow = next(row for row in rich_rows if len(row["languageCodes"].split()) > 8)
            assert overflow["streamMetadataArtwork.image"]
            assert overflow["streamMetadataArtwork.tooltip"] == "BR, DK, SE"
            app.env["tmdb_read_token"] = ""
            missing_logo = card_arg({"media": {"id": "tt999999999999", "name": "Fallback title", "type": "movie"}})
            app.ui("begin", session, "title", missing_logo, "0", "0", "1")
            fallback = ui_ids(app.ui("movie-artwork", session, missing_logo, "0", "0", "1"))
            assert fallback["movieLogo"]["hidden"] is True
            assert fallback["movieTitle"] == {"text": "Fallback title", "hidden": False}
            app.env["tmdb_read_token"] = TMDB_TOKEN
            card = card_arg({"media": {"id": DOWNLOAD_SOURCE_ID, "name": "Download fixture", "type": "movie"}})
            source = app.request(session, "title", card, "0", "0", "1")
            accent = "#3D6687"
            (scratch / "cache/popped" / ("stock-session-" + session + "-source-accent.json")).write_text(json.dumps(accent))
            source = app.request(session, "streams", card, "", "streams")
            download_rows = ui_ids(source)["streams"]["data"]["src"]
            assert download_rows[0]["streamAccent.background"] == accent
            download_check(app, session, download_rows, scratch)
            print("PASS direct file validation, duplicate filenames, live download progress, and cancellation")


if __name__ == "__main__":
    verify(Path(sys.argv[1]).resolve())
