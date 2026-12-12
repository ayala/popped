#!/usr/bin/env python3
"""Exercise the packaged Alfred commands and a local Stremio add-on fixture."""
import argparse
import hashlib
from collections import Counter
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import platform
import plistlib
import shutil
import stat
import subprocess
import struct
import tempfile
from threading import Thread
from time import monotonic, sleep
from urllib.parse import parse_qs, urlsplit
from zipfile import ZipFile
import zlib

from build import FORMAT_ASSETS, LUCIDE_ASSETS, ROOT, compile_program, uid
from poster_ui import UI_PACKAGE

MOVIE = {"id": "tt0056923", "name": "Charade", "type": "movie", "releaseInfo": "1963"}
NEWS = {"id": "tt9099101", "name": "Fixture News", "type": "series", "genres": [" News "]}
TALK = {"id": "tt9099102", "name": "Fixture Talk", "type": "series", "genres": ["Talk-Show"]}
REALITY = {"id": "tt9099103", "name": "Fixture Reality", "type": "series", "genres": ["Reality"]}
GAME_SHOW = {"id": "tt9099104", "name": "Fixture Game Show", "type": "series", "genres": ["Game-Show"]}
SERIES = {"id": "tt0386676", "name": "The Office", "type": "series", "releaseInfo": "2005–2013"}
EPISODES = [
    {"id": "tt0386676:1:1", "name": "Pilot", "season": 1, "number": 1},
    {"id": "tt0386676:1:2", "name": "Diversity Day", "season": 1, "number": 2},
    {"id": "tt0386676:0:1", "name": "Webisode", "season": 0, "number": 1},
    {"id": "tt0386676:2:1", "name": "The Dundies", "season": 2, "number": 1},
]
SAMPLE = "https://media.example.invalid/sample.mp4?token=fixture-token"
RICH_SOURCE_ID = "tt0000953"
DOWNLOAD_SOURCE_ID = "tt0000954"
DOWNLOAD_BYTES = b"\x1a\x45\xdf\xa3Synthetic Matroska fixture".ljust(524288, b"\x00")
ADDON = "/configured%2Ftenant"
MARKER = "synthetic-secret"
TMDB_TOKEN = "fixture-tmdb-read-token"
TMDB_API_KEY = "a" * 32
TMDB_DETAIL_QUERY = "?append_to_response=images&language=en-US&include_image_language=en,null"
TMDB_SERIES_QUERY = "?append_to_response=images,credits,content_ratings&language=en-US&include_image_language=en,null"
DETAIL_ONLY_ID = "tt0000999"

TEST_MAIN = """
import Foundation

if CommandLine.arguments.dropFirst().first == NuvioWorker.command {
    exit(NuvioWorker.serve() ? 0 : 1)
}
if CommandLine.arguments.dropFirst().first == "test-nuvio-torrentio" {
    let placeholder = NuvioTorrentio.keyPlaceholder
    let base = "https://torrentio.strem.fun/realdebrid=" + placeholder
    let key = "test-token_123"
    for path in ["/stream/movie/tt0013442.json", "/stream/series/tt0013442:2:3.json"] {
        let url = URL(string: base + path)!
        let resolved = NuvioTorrentio.authenticatedURL(url, key: key)
        precondition(resolved?.absoluteString == "https://torrentio.strem.fun/realdebrid=" + key + path)
        precondition(NuvioTorrentio.authenticatedURL(url, key: "../leak") == nil)
        precondition(NuvioTorrentio.authenticatedURL(URL(string: base + path + "?extra=true")!, key: key) == nil)
        precondition(NuvioTorrentio.authenticatedURL(URL(string: "https://example.org/realdebrid=" + placeholder + path)!, key: key) == nil)
    }
    let root = URL(string: "https://raw.githubusercontent.com/NuvioPlugin/All-in-One-Nuvio/main/")!
    let manifest = root.appendingPathComponent("manifest.json")
    precondition(NuvioTorrentio.matches(manifest, script: root.appendingPathComponent("providers/torrentio.js")))
    precondition(!NuvioTorrentio.matches(manifest, script: URL(string: "https://example.org/torrentio.js")!))
    let resource = "/" + String(repeating: "a", count: 40) + "/cached/0/Public%20Domain.mp4"
    let path = "/resolve/realdebrid/" + placeholder + resource
    let origin = "https://torrentio.strem.fun"
    precondition(NuvioTorrentio.playbackURL(origin + path, key: key)?.absoluteString ==
                 origin + "/resolve/realdebrid/" + key + resource)
    precondition(NuvioTorrentio.playbackURL("https://example.org" + path, key: key) == nil)
    precondition(NuvioTorrentio.playbackURL(origin + path + "?other=" + placeholder, key: key) == nil)
    precondition(NuvioTorrentio.playbackURL(origin + path + "%2F..", key: key) == nil)
    exit(0)
}
let env = ProcessInfo.processInfo.environment
let actions = SystemActions(
    play: { url, player in
        if player == "Missing Player" { throw PoppedError("Player unavailable.") }
        try record(["play", player, url.absoluteString])
    },
    copy: { url in try record(["copy", url.absoluteString]) }
)

func record(_ values: [String]) throws {
    let file = URL(fileURLWithPath: env["POPPED_TEST_EVENT"]!)
    try JSONEncoder().encode(values).write(to: file, options: .atomic)
}

try await runWorkflow(
    CommandLine.arguments,
    settings: Settings(
        env, catalogBase: URL(string: env["POPPED_TEST_CATALOG"]!)!,
        tmdbAPI: URL(string: env["POPPED_TEST_CATALOG"]! + "/tmdb")!,
        tmdbImages: URL(string: env["POPPED_TEST_CATALOG"]! + "/t/p/w500")!,
        downloadsDirectory: URL(fileURLWithPath: env["alfred_workflow_data"]!).appendingPathComponent("Downloads")
    ),
    system: actions
)
"""


def fixture_png(width=12, height=18, alpha=False):
    def chunk(kind, payload):
        body = kind + payload
        return struct.pack(">I", len(payload)) + body + struct.pack(">I", zlib.crc32(body))

    pixel = b"\x10\x40\xa0\xc0" if alpha else b"\x10\x40\xa0"
    pixels = (b"\x00" + pixel * width) * height
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6 if alpha else 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b""))


@contextmanager
def fixture_server():
    requests = Counter()
    image = fixture_png()
    portrait = fixture_png(400, 600)
    still = fixture_png(64, 36)
    large_still = fixture_png(1280, 720)
    wordmark = fixture_png(96, 34, alpha=True)
    streams = [
        {"name": "HD sample", "description": f"Sample video {SAMPLE}", "url": SAMPLE},
        {"name": "Torrent", "infoHash": "fake"},
        {"name": "YouTube", "ytId": "fake"},
        {"name": "External", "externalUrl": "https://example.invalid"},
        {"name": "Header-required", "url": SAMPLE,
         "behaviorHints": {"proxyHeaders": {"request": {"Authorization": "fixture"}}}},
    ]

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            if self.path.startswith("/nuvio/"):
                requests[self.path] += 1
                base = f"http://127.0.0.1:{self.server.server_port}"
                sample = "https://interactive-examples.mdn.mozilla.net/media/cc0-videos/flower.mp4"
                if self.path == "/nuvio/manifest.json":
                    body = json.dumps({"scrapers": [
                        {"id": "fixture", "filename": "provider.js", "name": "Fixture",
                         "supportedTypes": ["movie", "tv"], "enabled": True},
                        {"id": "unexpected", "filename": "unexpected.js", "name": "Unexpected",
                         "supportedTypes": ["movie", "tv"], "enabled": False},
                    ]})
                elif self.path == "/nuvio/provider.js":
                    body = f"""
                        module.exports.getStreams = async (id, type, season, episode) => {{
                            if (typeof process !== 'undefined' || typeof require !== 'undefined') return [];
                            const response = await fetch('{base}/nuvio/video.json?id=' + id);
                            const video = await response.json();
                            return [{{title: type === 'tv' ? 'Episode ' + season + ':' + episode : 'Movie ' + id,
                                      url: video.url}}];
                        }};
                    """
                elif self.path.startswith("/nuvio/video.json?id="):
                    body = json.dumps({"url": sample})
                else:
                    self.send_error(404)
                    return
                self.send_response(200)
                self.end_headers()
                self.wfile.write(body.encode())
                return
            if self.path.startswith("/tmdb/") and "&api_key=" in self.path:
                self.path, api_key = self.path.rsplit("&api_key=", 1)
                assert api_key == TMDB_API_KEY and self.headers.get("Authorization") is None
                requests["api-key:" + self.path] += 1
            elif self.path.startswith("/tmdb/"):
                assert self.headers.get("Authorization") == f"Bearer {TMDB_TOKEN}"
            requests[self.path] += 1
            response = None
            if self.path.startswith("/tmdb/find/"):
                if self.path == f"/tmdb/find/{MOVIE['id']}?external_source=imdb_id":
                    response = {"movie_results": [{"id": 123, "poster_path": "/correct-movie.jpg", "vote_average": 7.4, "vote_count": 99}],
                                "tv_results": [{"poster_path": "/wrong-tv.jpg"}]}
                elif self.path == f"/tmdb/find/{SERIES['id']}?external_source=imdb_id":
                    response = {"movie_results": [{"poster_path": "/wrong-movie.jpg"}],
                                "tv_results": [{"id": 456, "poster_path": None}]}
                elif self.path == "/tmdb/find/tt0045620?external_source=imdb_id":
                    response = {"movie_results": [{"id": 124, "poster_path": "/missing.jpg"}], "tv_results": []}
                elif self.path == f"/tmdb/find/{DETAIL_ONLY_ID}?external_source=imdb_id":
                    response = {"movie_results": [{"id": 1234}], "tv_results": []}
                elif self.path == "/tmdb/find/4455533?external_source=tvdb_id":
                    response = {"movie_results": [], "tv_results": [], "tv_episode_results": [
                        {"season_number": 1, "episode_number": 1, "still_path": "/wrong-episode.jpg"},
                        {"season_number": 2, "episode_number": 1, "still_path": "/episode-still.jpg"},
                    ]}
            elif self.path.startswith("/tmdb/discover/tv?"):
                filters = parse_qs(urlsplit(self.path).query)
                assert filters["without_genres"] == ["10763,10767"]
                assert filters["without_keywords"] == ["4325,310294,279883"]
                assert filters["include_adult"] == ["false"]
                if filters["sort_by"] == ["vote_average.desc"]:
                    assert filters["vote_count.gte"] == ["200"]
                if "air_date.gte" in filters:
                    assert "air_date.lte" in filters and "timezone" in filters
                page = int(filters["page"][0])
                response = {"total_results": 24, "results": [
                    {"id": 5000 + index, "name": f"Fixture Series {index}", "first_air_date": "2024-02-08",
                     "poster_path": "/correct-movie.jpg", "genre_ids": [10764] if index == 0 else [18]}
                    for index in range((page - 1) * 20, min(page * 20, 24))
                ]}
            elif self.path.startswith("/tmdb/tv/50") and self.path.endswith("/external_ids"):
                tmdb_id = int(self.path.split("/")[3])
                response = {"id": tmdb_id, "imdb_id": SERIES["id"] if tmdb_id == 5000 else f"tt{tmdb_id:07d}"}
            elif self.path.startswith("/tmdb/movie/now_playing?"):
                page = int(parse_qs(urlsplit(self.path).query)["page"][0])
                response = {"total_results": 24, "results": [
                    {"id": 5000 + index, "title": f"Now Playing {index}",
                     "release_date": "2026-11-06", "poster_path": "/correct-movie.jpg"}
                    for index in range((page - 1) * 20, min(page * 20, 24))
                ]}
            elif self.path.startswith("/tmdb/movie/50") and self.path.endswith("/external_ids"):
                tmdb_id = int(self.path.split("/")[3])
                response = {"id": tmdb_id, "imdb_id": f"tt{tmdb_id:07d}"}
            elif self.path in ("/tmdb/movie/123/images?include_image_language=en,null",
                               "/tmdb/movie/123" + TMDB_DETAIL_QUERY, "/tmdb/movie/1234" + TMDB_DETAIL_QUERY):
                images = {
                    "posters": [
                        {"file_path": "/with-title.jpg", "iso_639_1": "en", "width": 800, "height": 1200, "vote_count": 42},
                        {"file_path": "/landscape.jpg", "iso_639_1": None, "width": 900, "height": 500, "vote_count": 41},
                        {"file_path": "/lower-ranked.jpg", "iso_639_1": None, "width": 800, "height": 1200, "vote_count": 1},
                        {"file_path": "/textless.jpg", "iso_639_1": None, "width": 400, "height": 600, "vote_count": 3},
                    ],
                    "logos": [{"file_path": "/english-logo.png", "iso_639_1": "en"}],
                }
                tmdb_id = int(self.path.split("/")[3].split("?")[0])
                response = images if "/images?" in self.path else {
                    "id": tmdb_id, "imdb_id": MOVIE["id"] if tmdb_id == 123 else DETAIL_ONLY_ID,
                    "vote_average": 7.4, "vote_count": 99, "images": images,
                }
            elif self.path == "/tmdb/movie/1234/videos":
                response = {"results": [
                    {"site": "YouTube", "type": "Teaser", "key": "abc123ABC45", "official": True},
                    {"site": "Vimeo", "type": "Trailer", "key": "vimeo123456", "official": True},
                    {"site": "YouTube", "type": "Trailer", "key": "abcdefghijk", "official": False},
                    {"site": "YouTube", "type": "Trailer", "key": "ABC456abc78", "official": True},
                ]}
            elif self.path == "/tmdb/tv/456" + TMDB_SERIES_QUERY:
                response = {"id": 456, "genres": [{"name": "Comedy"}],
                            "credits": {"cast": [{"name": "Steve Carell"}]},
                            "content_ratings": {"results": [{"iso_3166_1": "US", "rating": "TV-14"}]},
                            "networks": [{"name": "NBC", "logo_path": "/studio-logo.png"}], "images": {
                    "posters": [{"file_path": "/textless.jpg", "iso_639_1": None, "width": 400, "height": 600}],
                    "logos": [{"file_path": "/english-logo.png", "iso_639_1": "en"}],
                }}
            elif self.path == "/tmdb/tv/456/season/1":
                response = {"season_number": 1, "episodes": [
                    {"episode_number": 1, "runtime": 23}, {"episode_number": 2, "runtime": 22},
                ]}
            elif self.path == "/tmdb/movie/999" + TMDB_DETAIL_QUERY:
                response = {"id": 999, "imdb_id": MOVIE["id"], "vote_average": 9.9, "vote_count": 99,
                            "images": {"posters": [{"file_path": "/wrong-id.jpg", "iso_639_1": None,
                                                    "width": 500, "height": 750}]}}
            elif self.path == "/tmdb/movie/124/images?include_image_language=en,null":
                response = {
                    "posters": [{"file_path": "/with-title.jpg", "iso_639_1": "en", "width": 800, "height": 1200}],
                    "backdrops": [{"file_path": "/still.jpg", "iso_639_1": None, "width": 1280, "height": 720}],
                    "logos": [{"file_path": "/english-logo.png", "iso_639_1": "en"}],
                }
            elif self.path in ("/t/p/original/episode-still.jpg", "/t/p/w780/textless.jpg", "/t/p/w500/english-logo.png", "/t/p/w500/studio-logo.png"):
                assert self.headers.get("Authorization") is None
                self.send_response(200)
                self.send_header("Content-Type", "image/png")
                self.end_headers()
                assets = {"studio-logo.png": wordmark, "english-logo.png": wordmark, "textless.jpg": portrait, "episode-still.jpg": still}
                self.wfile.write(assets[self.path.rsplit("/", 1)[1]])
                return
            elif self.path.startswith(("/t/p/", "/art/")):
                assert self.headers.get("Authorization") is None
                if self.path != "/t/p/w500/missing.jpg":
                    self.send_response(200)
                    self.send_header("Content-Type", "image/png")
                    self.end_headers()
                    self.wfile.write(image)
                    return
            elif self.path in ("/episode-stills/pilot.png", "/episode-stills/diversity-day.png"):
                assert self.headers.get("Authorization") is None
                self.send_response(200)
                self.send_header("Content-Type", "image/png")
                self.end_headers()
                self.wfile.write(large_still if self.path.endswith("/pilot.png") else still)
                return
            elif self.path == f"{ADDON}/manifest.json?ticket={MARKER}":
                response = {"id": "local.fixture.addon"}
            elif self.path == "/fixture-download/redirect":
                self.send_response(302)
                self.send_header("Location", "/fixture-download/video")
                self.end_headers()
                return
            elif self.path in ("/fixture-download/video", "/fixture-download/cancel", "/fixture-download/playlist"):
                self.send_response(200)
                self.send_header("Content-Type", "application/force-download")
                self.send_header("Content-Disposition", 'attachment; filename="Fixture video.mkv"')
                if not self.path.endswith("/playlist"):
                    self.send_header("Content-Length", str(len(DOWNLOAD_BYTES)))
                self.end_headers()
                if not self.path.endswith("/playlist"):
                    half = len(DOWNLOAD_BYTES) // 2
                    self.wfile.write(DOWNLOAD_BYTES[:half])
                    self.wfile.flush()
                    sleep(4 if self.path.endswith("/cancel") else 1.8)
                    try:
                        self.wfile.write(DOWNLOAD_BYTES[half:])
                    except (BrokenPipeError, ConnectionResetError):
                        pass
                else:
                    self.wfile.write(b"#EXTM3U\n#EXTINF:2\n")
                return
            elif self.path == f"{ADDON}/stream/movie/{DOWNLOAD_SOURCE_ID}.json?ticket={MARKER}":
                host = f"http://127.0.0.1:{self.server.server_port}/fixture-download"
                response = {"streams": [
                    {"name": "Download fixture", "url": f"{host}/redirect"},
                    {"name": "Playlist fixture", "url": f"{host}/playlist"},
                    {"name": "Cancel fixture", "url": f"{host}/cancel"},
                ]}
            elif self.path in [f"{ADDON}/stream/{kind}/{video_id}.json?ticket={MARKER}" for kind, video_id in
                               [("movie", MOVIE["id"]), ("series", EPISODES[0]["id"])]]:
                response = {"streams": streams}
            elif self.path in (
                f"{ADDON}/stream/movie/{RICH_SOURCE_ID}.json?ticket={MARKER}",
                f"{ADDON}/stream/series/{RICH_SOURCE_ID}:1:1.json?ticket={MARKER}",
            ):
                response = {"streams": [
                    {"name": "[RD+] Sample provider 4k DV / HDR",
                     "description": "Film / Alternate Title.WEB-DL.2160p.mkv 👤 36 💾 4.96 GB ⚙️ EXT 🇬🇧 / 🇨🇿",
                     "behaviorHints": {"filename": "Film.WEB-DL.2160p.DV.HDR.mkv"}, "url": SAMPLE},
                    {"name": "1080p", "description": "Other release / name.1080p.BluRay.mkv", "url": SAMPLE},
                    {"name": "720p", "description": "Many languages.mkv 👤 42 💾 2 GB 🇬🇧 🇨🇿 🇫🇷 🇩🇪 🇪🇸 🇮🇹 🇯🇵 🇧🇷 🇩🇰 🇸🇪", "url": SAMPLE},
                    {"name": "4K UHD Dolby Vision HDR Dolby TrueHD Dolby Atmos IMAX Enhanced THX",
                     "description": "Fixture.HDR10+.mkv",
                     "title": f"{'Long release name ' * 14}💾 438.02 MB", "url": SAMPLE},
                    {"name": "1080p HDR10 DTS:X", "description": "Regular.Blu-ray.mkv", "url": SAMPLE},
                    {"name": "1080p DTS", "url": SAMPLE},
                    {"name": "Sample provider", "description": "Clayface (2026) Rus 1080р TELESYNC ViruseProject", "url": SAMPLE},
                    {"name": "Sample provider", "description": "Clayface.avi", "url": SAMPLE},
                    {"name": "480p SDR", "description": "480p_WEB-DL.SDR.mkv", "url": SAMPLE},
                    {"name": "1440p", "description": "1440p-WEBRip.mp4", "url": SAMPLE},
                    {"name": "360p", "description": "360p.CAMRip.mp4", "url": SAMPLE},
                    {"name": "Sample provider", "description": "Clip.ts", "url": SAMPLE},
                    {"name": "Sample provider", "description": "Show.S01E01.DVDRip.mkv", "url": SAMPLE},
                    {"name": "576p", "description": "Show.S01E01.HLG.HDTV.mkv 👤 1234 💾 438.02 MB 🇬🇧 🇫🇷", "url": SAMPLE},
                    {"name": "1080p", "description": "Show.S01E01.BDRip.mkv 🇬🇧 🇫🇷", "url": SAMPLE},
                    {"name": "2160p", "description": "Show.S01E01.BluRay.REMUX.mkv", "url": SAMPLE},
                    {"name": "1080i HDTV", "description": "Show.S01E01.HDTV.mkv", "url": SAMPLE},
                ]}
            elif self.path == f"{ADDON}/stream/series/{EPISODES[1]['id']}.json?ticket={MARKER}":
                response = {"streams": streams[1:]}
            elif self.path == f"{ADDON}/stream/series/{EPISODES[3]['id']}.json?ticket={MARKER}":
                response = {"streams": []}
            elif self.path == f"/meta/movie/{MOVIE['id']}.json":
                response = {"meta": {"imdbRating": "8.2", "trailers": [
                    {"source": "https://example.invalid", "type": "Trailer"},
                    {"source": "Rn89Ab3-X0Q", "type": "Trailer"},
                ]}}
            elif self.path == f"/meta/movie/{DETAIL_ONLY_ID}.json":
                response = {"meta": {"moviedb_id": 1234, "imdbRating": "6.8"}}
            elif self.path == f"/meta/series/{SERIES['id']}.json":
                host = f"http://127.0.0.1:{self.server.server_port}"
                videos = [
                    EPISODES[0] | {"thumbnail": f"{host}/episode-stills/pilot.png", "released": "2005-03-24",
                                   "overview": "The branch meets a documentary crew."},
                    EPISODES[1] | {"thumbnail": f"{host}/episode-stills/diversity-day.png", "released": "2005-03-29"},
                    EPISODES[2],
                    EPISODES[3] | {"tvdb_id": 4455533},
                ]
                response = {"meta": {"name": SERIES["name"], "genres": ["Comedy"], "videos": videos, "moviedb_id": 2316}}
            elif self.path.startswith("/catalog/"):
                _, _, kind, endpoint = self.path.split("/", maxsplit=3)
                if endpoint == "top.json" or endpoint.startswith("all/search="):
                    title = MOVIE if kind == "movie" else SERIES
                    metas = [title]
                    if kind == "series" and endpoint == "top.json":
                        metas += [NEWS, TALK, REALITY, GAME_SHOW]
                    if kind == "series" and endpoint == "all/search=Fixture.json":
                        metas = [NEWS, TALK, REALITY, GAME_SHOW]
                    if endpoint == "all/search=Missing.json":
                        metas = [MOVIE | {"id": "tt0045620", "name": "Missing Poster"}]
                    if endpoint == "all/search=Unavailable.json":
                        metas = [MOVIE | {"id": "tt0076791", "name": "Unavailable API"}]
                    if endpoint == "all/search=Partial.json":
                        metas = [MOVIE | {"id": f"tt909900{n}", "name": f"Fixture movie {n}"} for n in range(7)]
                    if kind == "series" and endpoint == "all/search=Ongoing.json":
                        metas = [SERIES | {"id": "tt11198330", "name": "Ongoing Series", "releaseInfo": "2022- "},
                                 SERIES | {"id": "tt10919420", "name": "Second Series", "releaseInfo": "2021–"},
                                 SERIES]
                    if (endpoint == "all/search=Empty.json"
                        or kind == "series" and endpoint in {"all/search=Charade.json", "all/search=Partial.json",
                                                              "all/search=Missing.json", "all/search=Unavailable.json"}
                        or kind == "movie" and endpoint in {"all/search=The%20Office.json", "all/search=Ongoing.json"}):
                        metas = []
                    response = {"metas": [meta | {
                        "poster": f"http://127.0.0.1:{self.server.server_port}/art/{meta['id']}.png",
                        "description": "Fixture summary for this title.",
                    } for meta in metas]}
            self.send_response(200 if response is not None else 404)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(json.dumps(response).encode())

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield f"http://127.0.0.1:{server.server_port}", requests
        finally:
            server.shutdown()
            thread.join()


class Alfred:
    def __init__(self, package_dir, directory, **config):
        self.directory = package_dir
        self.env = os.environ | {
            "alfred_workflow_data": str(directory / "data"),
            "alfred_workflow_cache": str(directory / "cache"),
            "addon_manifest": "", "media_player": "IINA", "alternate_player": "VLC",
            "tmdb_read_token": "",
        } | config

    def script(self, key, text):
        result = subprocess.run([self.directory / "popped", key, text],
                                cwd=self.directory, env=self.env, capture_output=True, text=True,
                                check=True, timeout=23)
        assert not result.stderr, result.stderr
        assert MARKER not in result.stdout and "fixture-token" not in result.stdout
        return json.loads(result.stdout)

    def ui(self, *args):
        launcher = self.directory / UI_PACKAGE / "run"
        result = subprocess.run([launcher, "ui", *args], cwd=launcher.parent, env=self.env,
                                capture_output=True, text=True, check=True, timeout=25)
        assert not result.stderr, result.stderr
        assert all(value not in result.stdout for value in (MARKER, "fixture-token", TMDB_TOKEN, TMDB_API_KEY))
        return json.loads(result.stdout)

    def filter(self, query=""):
        items = self.script("filter", query)["items"]
        assert isinstance(items, list) and all(isinstance(item["title"], str) for item in items)
        return items

    def select(self, item, modifier=None):
        source = item if modifier is None else item["mods"][modifier]
        result = self.script("action", source["arg"])["alfredworkflow"]
        return result["variables"]["popped_route"], result["arg"]

    def navigate(self, item, modifier=None):
        route, arg = self.select(item, modifier)
        assert route == "browse"
        keyword = "poppedlist"
        assert arg == keyword or arg.startswith(keyword + " "), arg
        return arg[len(keyword):].lstrip()

    def notice(self, item, modifier=None):
        route, arg = self.select(item, modifier)
        assert route == "notice"
        return arg


def pick(items, title):
    for item in items:
        if item["title"] == title:
            return item
    raise AssertionError(f"Missing {title!r} in {[item['title'] for item in items]}")


def unpack(package_path, directory):
    with ZipFile(package_path) as package:
        assert package.testzip() is None
        assert set(package.namelist()) == {"info.plist", "icon.png", "popped", f"{UI_PACKAGE}/ui.json",
                                         f"{UI_PACKAGE}/run",
                                         f"{UI_PACKAGE}/poster-placeholder.png", f"{UI_PACKAGE}/keyboard.json",
                                         f"{UI_PACKAGE}/search-kernel.png",
                                         f"{UI_PACKAGE}/lucide-license.txt",
                                         f"{UI_PACKAGE}/episode-rail.html", f"{UI_PACKAGE}/selection-tick.wav",
                                         f"{UI_PACKAGE}/episode-selection-tick.wav",
                                         f"{UI_PACKAGE}/episode-watched.svg", f"{UI_PACKAGE}/back-chevron.svg",
                                         f"{UI_PACKAGE}/NuvioDemo/manifest.json",
                                         f"{UI_PACKAGE}/NuvioDemo/providers/sample.js",
                                         *(f"{UI_PACKAGE}/{asset}" for asset in (*LUCIDE_ASSETS, *FORMAT_ASSETS))}
        assert (package.getinfo("popped").external_attr >> 16) & stat.S_IXUSR
        assert (package.getinfo(f"{UI_PACKAGE}/run").external_attr >> 16) & stat.S_IXUSR
    directory.mkdir()
    subprocess.run(["/usr/bin/ditto", "-x", "-k", package_path, directory], check=True)
    subprocess.run(["/usr/bin/plutil", "-lint", directory / "info.plist"], check=True)
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", directory / "popped"], check=True)
    arch = subprocess.check_output(["/usr/bin/lipo", "-archs", directory / "popped"], text=True)
    assert set(arch.split()) == {"arm64", "x86_64"}
    assert (directory / "icon.png").read_bytes()[:8] == b"\x89PNG\r\n\x1a\n"
    return plistlib.loads((directory / "info.plist").read_bytes())


def check_public(app):
    home = app.filter()
    trending = app.filter(app.navigate(pick(home, "Trending Movies")))
    assert any("Movie" in item.get("subtitle", "") for item in trending)
    trending_series = app.filter(app.navigate(pick(home, "Trending Series")))
    assert any("Series" in item.get("subtitle", "") for item in trending_series)
    movie = pick(app.filter("movie: Charade"), "Charade")
    missing = pick(app.filter(app.navigate(movie)), "Streams unavailable")
    assert "Configure Workflow" in missing["subtitle"]
    series = pick(app.filter("series: The Office"), "The Office")
    season = pick(app.filter(app.navigate(series)), "Season 1")
    assert pick(app.filter(app.navigate(season)), "S01E01 · Pilot")["valid"]
    print("PASS packaged Script Filter and public Cinemeta movie/series search, trending, and episodes")
    session = app.ui("init", "")["variables"]["session"]
    charts = ui_request(app, session, "catalog", "", "movie", "0", "reset")
    assert len(poster_rows(charts)) == 12
    assert any(row["artwork"] and Path(row["artwork"]).is_absolute() for row in poster_rows(charts))
    search = ui_request(app, session, "catalog", "Charade", "movie", "0", "reset")
    row = next(row for row in poster_rows(search) if row["media"]["id"] == "tt0056923")
    assert Path(row["artwork"]).is_file()
    print("PASS public Cinemeta primary grid and real artwork for the Charade search")
    second = ui_request(app, session, "catalog", "", "movie", "0", "next")
    assert second["variables"]["page"] == "1" and ui_ids(second)["range"]["text"].startswith("13–24")
    assert second["replace"]["ids"]["posters"]["components"][0]["components"][1]["focus"] == "{var:focusPosters}"
    assert_arrow_graph(second)
    check_zoom(app, session)


def check_zoom(app, session):
    # Page changes and zoom both preserve access to the same catalog.
    frames = {}
    for previous, step, next_zoom in [
        ("3", "-1", "2"), ("2", "-1", "1"), ("1", "-1", "0"),
        ("0", "1", "1"), ("1", "1", "2"),
        ("2", "1", "3"), ("3", "-1", "2"), ("2", "reset", "3"),
    ]:
        result = ui_request(app, session, "zoom-catalog", "", "movie", "1", step, previous, "11")
        dims = result["replace"]["ids"]["posters"]
        assert result["variables"]["zoom"] == next_zoom
        assert (dims["cols"], dims["rows"]) == (6, 2)
        assert len(dims["components"]) == 12
        assert result["variables"]["gridIndex"] == "11" and result["variables"]["page"] == "1"
        assert dims["components"][11]["components"][1]["focus"] == "{var:focusPosters}"
        assert_arrow_graph(result)
        frame = result["window"]["resize"]
        size = (frame["width"], frame["height"])
        assert size == frames.setdefault(next_zoom, size)
        tile = dims["components"][0]
        card = tile["constraints"]["size"]
        spacing = dims["spacing"]
        size = dims["constraints"]["size"]
        assert spacing == 7
        assert size["height"] == 2 * (card["height"] + 6) + spacing == frame["height"] - 177
        assert dims["constraints"]["stretch"] == tile["constraints"]["stretch"] == "horizontal"
        assert "width" not in size and "width" not in card
        for tile in dims["components"]:
            surface = tile["components"][0]
            art = surface["components"][0]
            art_width = surface["constraints"]["size"]["width"] - 2 * surface["padding"]
            assert art["resize"] == "fit" and art["constraints"]["size"]["height"] * 2 == art_width * 3
            assert surface["cornerradius"] == art["cornerradius"] + surface["padding"]
        assert all(len(tile["components"][0]["components"]) == 1 for tile in dims["components"])
    for smaller, larger in [("0", "1"), ("1", "2"), ("2", "3")]:
        assert all(a <= b for a, b in zip(frames[smaller], frames[larger]))
    print("PASS keyboard paging, focus handoffs, and all four window zoom steps")


def ui_request(app, session, scope, *fields):
    if scope == "catalog" and len(fields) == 4:
        fields = (*fields, "1")
    assert "update" in app.ui("begin", session, scope, *fields)
    return app.ui("load", session, scope, *(fields[:2] if scope == "episode" else fields))


def ui_ids(output):
    return output["update"]["ids"]


def assert_arrow_graph(response, selection_sound=False):
    grid = response["replace"]["ids"]["posters"]
    tiles = grid["components"]
    cols, count = grid["cols"], len(tiles)
    for index, tile in enumerate(tiles):
        actions = {entry["shortcut"]: entry["action"] for entry in tile["shortcuts"]}
        assert set(actions) == {"↑", "↓", "←", "→"}
        row, col = divmod(index, cols)
        expected = {
            "←": max(0, index - 1), "→": min(index + 1, count - 1),
            "↑": index - cols if row else None,
            "↓": min(index + cols, count - 1) if index - col + cols < count else index,
        }
        for key, target in expected.items():
            action = actions[key]
            if selection_sound and target is not None and target != index:
                action, sound = action
                assert sound == {
                    "type": "script", "src": "run", "async": True,
                    "args": ["ui", "selection-sound", "{var:session}"],
                }
            assert action["type"] == "json"
            change = action["src"]
            if target is None:
                assert ui_ids(change)["search"] == {"focus": True}
                assert ui_ids(change)[f"posterTile{index}"]["border"]["width"] == 0
                assert change["variables"]["focusPosters"] is False
                assert "gridIndex" not in change["variables"]
            elif target == index:
                assert change == {}
            else:
                assert ui_ids(change)[f"posterHit{target}"]["focus"] is True
                assert change["variables"]["gridIndex"] == str(target)
                assert "replace" not in change and "posterCaption" in ui_ids(change)


def poster_rows(output):
    return json.loads(output["variables"]["cards"])


def card_arg(card):
    return json.dumps(card)


def image_key(url):
    return "poster-" + hashlib.sha256(url.encode()).hexdigest() + ".jpg"


def check_movie_feeds(app, requests):
    app.env["tmdb_read_token"] = TMDB_TOKEN
    session = app.ui("init", "")["variables"]["session"]
    menu = ui_ids(app.ui("movie-feed-open", session, "movie", "", "1", "0", "[]"))
    assert menu["movieFeedOverlay"] == {"hidden": False}
    assert menu["movieFeedChoices"]["focus"] is True and menu["movieFeedChoices"]["select"] == "trending"
    series_picker = ui_ids(app.ui("movie-feed-open", session, "series", "", "1", "0", "[]"))
    assert [row["uid"] for row in series_picker["movieFeedChoices"]["data"]["src"]] == [
        "trending", "airing_today", "on_the_air", "popular", "top_rated",
    ]
    assert app.ui("movie-feed-open", session, "movie", "Some search", "1", "0", "[]") == {}
    first = ui_request(app, session, "movie-feed", "now_playing", "1", "movie", "")
    assert ui_ids(first)["movieFeedPicker"]["hidden"] is False
    assert ui_ids(first)["section"]["text"] == "Now Playing"
    cards = poster_rows(first)
    assert [card["media"]["name"] for card in cards] == [f"Now Playing {index}" for index in range(12)]
    assert cards[0]["media"]["id"] == "tt0005000"
    second = ui_request(app, session, "catalog", "", "movie", "0", "next", "1")
    assert [card["media"]["name"] for card in poster_rows(second)] == [f"Now Playing {index}" for index in range(12, 24)]
    assert ui_ids(second)["next"]["enabled"] is False
    check_zoom(app, session)
    back = ui_request(app, session, "catalog", "", "movie", "1", "previous", "1")
    assert poster_rows(back) == cards
    assert requests["/tmdb/movie/now_playing?language=en-US&page=1"] == 1
    assert requests["/tmdb/movie/now_playing?language=en-US&page=2"] == 1
    assert requests["/tmdb/movie/5000/external_ids"] == 1
    search = ui_request(app, session, "catalog", "Partial", "movie", "0", "reset", "1")
    assert ui_ids(search)["movieFeedPicker"]["hidden"] is True
    assert ui_ids(search)["section"]["text"] == "Search Results"
    series = ui_request(app, session, "catalog", "", "series", "0", "category", "1")
    assert ui_ids(series)["movieFeedPicker"]["hidden"] is False
    assert ui_ids(series)["section"]["text"] == "Trending Series"
    assert [card["media"]["id"] for card in poster_rows(series)] == [SERIES["id"], REALITY["id"]]
    search_genres = ui_request(app, session, "catalog", "Fixture", "series", "0", "reset", "1")
    assert [card["media"]["id"] for card in poster_rows(search_genres)] == [NEWS["id"], TALK["id"], REALITY["id"], GAME_SHOW["id"]]
    movies = ui_request(app, session, "catalog", "", "movie", "0", "category", "1")
    assert poster_rows(movies) == cards
    airing = ui_request(app, session, "movie-feed", "airing_today", "1", "series", "")
    assert ui_ids(airing)["section"]["text"] == "Airing Today"
    assert "Switch Media   ·   ⌘K Lists" in ui_ids(airing)["browseKeys"]["text"]
    media = poster_rows(airing)[0]["media"]
    assert (media["type"], media["id"], media["releaseInfo"]) == ("series", SERIES["id"], "2024")
    assert [card["media"]["name"] for card in poster_rows(airing)] == [f"Fixture Series {index}" for index in range(12)]
    airing_next = ui_request(app, session, "catalog", "", "series", "0", "next", "1")
    assert [card["media"]["name"] for card in poster_rows(airing_next)] == [f"Fixture Series {index}" for index in range(12, 24)]
    assert ui_ids(airing_next)["next"]["enabled"] is False
    restored_movies = ui_request(app, session, "catalog", "", "movie", "0", "category", "1")
    assert poster_rows(restored_movies) == cards
    restored_series = ui_request(app, session, "catalog", "", "series", "0", "category", "1")
    assert poster_rows(restored_series) == poster_rows(airing)
    assert app.ui("begin", session, "movie-feed", "airing_today", "1", "movie", "") == {}
    assert_arrow_graph(movies)
    trending = ui_request(app, session, "movie-feed", "trending", "1", "movie", "")
    assert ui_ids(trending)["section"]["text"] == "Trending Movies"
    assert poster_rows(trending) != cards
    print("PASS movie feed paging, cached IMDb mapping, category and search isolation, and local poster navigation")


def check_native_fixture(app, event, requests):
    base = app.env["POPPED_TEST_CATALOG"]
    assert app.ui("init", "")["variables"]["category"] == "movie"
    app.env["default_media_type"] = "series"
    assert app.ui("init", "")["variables"]["category"] == "series"
    assert app.ui("init", "movie: Charade")["variables"]["category"] == "movie"
    app.env["default_media_type"] = "invalid"
    assert app.ui("init", "")["variables"]["category"] == "movie"
    app.env.pop("default_media_type")
    init = app.ui("init", "series: The Office")
    session = init["variables"]["session"]
    assert ui_ids(init)["search"]["text"] == "The Office" and init["variables"]["category"] == "series"
    assert ui_ids(init)["categoryIcon"]["image"]["src"] == "tv.svg"
    loading = app.ui("begin", session, "catalog", "Partial", "movie", "0", "reset", "1")
    assert ui_ids(loading)["categoryIcon"]["image"]["src"] == "film.svg"
    assert "posters" not in ui_ids(loading) and "gridCount" not in loading["variables"]
    assert "focusPosters" not in loading["variables"] and "gridBorderWidth" not in loading["variables"]
    partial = app.ui("load", session, "catalog", "Partial", "movie", "0", "reset", "1")
    assert len(poster_rows(partial)) == 7
    assert_arrow_graph(partial)
    app.env["selection_sound"] = "on"
    with_sound = app.ui("load", session, "catalog", "Partial", "movie", "0", "reset", "1")
    assert_arrow_graph(with_sound, selection_sound=True)
    app.env.pop("selection_sound")
    assert partial["replace"]["ids"]["posters"]["components"][0]["components"][0]["border"] == {"width": "{var:gridBorderWidth}", "colour": "#FFFFFFCC"}
    category = app.ui("browser-focus", session, "category", "4")
    assert ui_ids(category)["category"]["focus"] is True
    assert ui_ids(category)["posterTile4"]["border"]["width"] == 0
    assert "gridIndex" not in category["variables"]
    resumed = app.ui("grid-focus", session, "7", "4")
    assert ui_ids(resumed)["posterHit4"]["focus"] is True
    assert resumed["variables"]["gridBorderWidth"] == 3
    assert ui_ids(resumed)["posterTile4"]["background"] == "#FFFFFF26"
    assert ui_ids(category)["posterTile4"]["background"] == "#FFFFFF00"
    assert ui_ids(resumed)["posterTile4"]["border"] == {"width": 3, "colour": "#FFFFFFCC"}
    assert ui_ids(category)["categoryGroup"]["background"] == {"light": "#00000038", "dark": "#FFFFFF45"}
    assert ui_ids(resumed)["categoryGroup"]["background"] == {"light": "#00000012", "dark": "#FFFFFF16"}
    dropdown = ui_ids(app.ui("category-open", session, "series", "", "1", "4", "[]"))
    assert dropdown["categoryOverlay"]["hidden"] is False and dropdown["categoryPick-series"]["focus"]
    assert dropdown["categoryRow-series"]["background"] == "#FFFFFF"
    assert dropdown["categoryLabel-series"]["colour"] == "#000000"
    empty_query = app.ui("init", "")
    right = ui_ids(empty_query)["rightBoundary"]["shortcuts"][0]
    assert right["shortcut"] == "→" and right["action"]["args"][3] == "category"
    empty = ui_request(app, session, "catalog", "Empty", "movie", "0", "reset")
    assert poster_rows(empty) == []
    assert ui_ids(empty)["search"]["focus"] == "{var:focusPosters}"
    assert ui_ids(app.ui("grid-focus", session, "0", "0"))["search"]["focus"] is True
    print("PASS partial and empty grids, in-process arrow graph, and stable pending focus")
    # Version 1 stored no artwork fields in history.
    history = Path(app.env["alfred_workflow_data"]) / "history.json"
    history.parent.mkdir()
    history.write_text(json.dumps({"recent": [
        {"media": MOVIE, "playedAt": 800_000_000},
        {"media": SERIES, "episode": EPISODES[2], "playedAt": 800_000_000},
    ], "watched": {}}))
    recent_ui = app.ui("begin", session, "catalog", "", "recent", "0", "reset", "1")
    assert ui_ids(recent_ui)["categoryIcon"]["image"]["src"] == "history.svg"
    existing = poster_rows(app.ui("load", session, "catalog", "", "recent", "0", "reset", "1"))
    assert [item["media"]["id"] for item in existing] == [MOVIE["id"]]
    app.env["tmdb_read_token"] = TMDB_TOKEN
    assert app.ui("load", session, "catalog", "", "movie", "0", "reset", "1") == {}
    movie = poster_rows(ui_request(app, session, "catalog", "", "movie", "0", "reset"))[0]
    assert movie["media"]["id"] == MOVIE["id"] and movie["media"]["name"] == MOVIE["name"]
    thumbnail = Path(movie["artwork"])
    assert thumbnail.name == image_key(f"{base}/t/p/w500/correct-movie.jpg")
    assert thumbnail.read_bytes().startswith(b"\xff\xd8")
    assert requests[f"/tmdb/find/{MOVIE['id']}?external_source=imdb_id"] == 1
    assert requests["/t/p/w500/correct-movie.jpg"] == 1 and requests[f"/art/{MOVIE['id']}.png"] == 0
    poster_rows(ui_request(app, session, "catalog", "Charade", "movie", "0", "reset"))
    assert requests[f"/tmdb/find/{MOVIE['id']}?external_source=imdb_id"] == 1
    assert requests["/t/p/w500/correct-movie.jpg"] == 1 and requests["/t/p/w500/wrong-tv.jpg"] == 0

    series = poster_rows(ui_request(app, session, "catalog", "The Office", "series", "0", "reset"))[0]
    assert Path(series["artwork"]).name == image_key(f"{base}/art/{SERIES['id']}.png")
    assert requests[f"/tmdb/find/{SERIES['id']}?external_source=imdb_id"] == 1
    assert requests["/t/p/w500/wrong-movie.jpg"] == 0
    missing = poster_rows(ui_request(app, session, "catalog", "Missing", "movie", "0", "reset"))[0]
    assert Path(missing["artwork"]).name == image_key(f"{base}/art/tt0045620.png")
    assert requests["/t/p/w500/missing.jpg"] == 1
    unavailable = poster_rows(ui_request(app, session, "catalog", "Unavailable", "movie", "0", "reset"))[0]
    assert Path(unavailable["artwork"]).name == image_key(f"{base}/art/tt0076791.png")
    app.env["tmdb_read_token"] = ""
    no_token = poster_rows(ui_request(app, session, "catalog", "", "movie", "0", "reset"))[0]
    assert Path(no_token["artwork"]).name == image_key(f"{base}/art/{MOVIE['id']}.png")
    assert requests[f"/tmdb/find/{MOVIE['id']}?external_source=imdb_id"] == 1
    print("PASS TMDB IMDb matching, movie/series type checks, cache reuse, and Cinemeta fallback")

    for mode in ("movie", "series"):
        for title in (MOVIE, SERIES):
            results = ui_request(app, session, "catalog", title["name"], mode, "0", "reset")
            assert ui_ids(results)["section"]["text"] == "Search Results"
            expected = [title["id"]] if title["type"] == mode else []
            assert [row["media"]["id"] for row in poster_rows(results)] == expected
        results = ui_request(app, session, "catalog", "Both", mode, "0", "reset")
        assert [row["media"]["type"] for row in poster_rows(results)] == [mode]
    assert [row["media"]["id"] for row in poster_rows(
        ui_request(app, session, "catalog", MOVIE["name"], "recent", "0", "reset")
    )] == [MOVIE["id"]]
    assert not poster_rows(ui_request(app, session, "catalog", SERIES["name"], "recent", "0", "reset"))
    assert {row["media"]["type"] for row in poster_rows(ui_request(app, session, "catalog", "", "series", "0", "reset"))} == {"series"}
    print("PASS separate movie, series, and Recently Watched search")

    for current, step, target, heading in [
        ("movie", "1", "series", "Trending Series"),
        ("series", "1", "recent", "Recently Watched"),
        ("recent", "1", "movie", "Trending Movies"),
        ("movie", "-1", "recent", "Recently Watched"),
        ("recent", "-1", "series", "Trending Series"),
        ("series", "-1", "movie", "Trending Movies"),
    ]:
        fields = ("", current, step, "1")
        start = app.ui("begin", session, "cycle-category", *fields)
        assert start["variables"]["category"] == target
        results = app.ui("load", session, "cycle-category", *fields)
        assert results["variables"]["page"] == "0" and ui_ids(results)["section"]["text"] == heading
    print("PASS category cycling in both directions, wraparound, and page reset")

    ongoing = ui_request(app, session, "catalog", "Ongoing", "series", "0", "reset")
    pointer = ongoing["replace"]["ids"]["posterPointer"]
    assert pointer["opacity"] == 0 and pointer["constraints"]["insets"]["top"] == 5
    assert pointer["behaviour"]["selection"]["hover"]
    for events in (pointer["events"], ongoing["replace"]["ids"]["posters"]["components"][1]["components"][1]["events"]):
        snapshot, begin_title, load_title, artwork_title = events[-1]["action"]
        assert snapshot["variables"]["titlePreviousIndex"] == "{var:gridIndex}"
        assert begin_title["args"][4:] == load_title["args"][4:] == artwork_title["args"][3:]
        assert begin_title["args"][4:] == ["{var:titleCard}", "{var:titleIndex}", "{var:titlePreviousIndex}", "{var:titleZoom}"]
    assert [row["detail"] for row in pointer["data"]["src"]] == ["2022", "2021", "2005–2013"]
    opening = ui_ids(app.ui("begin", session, "title", card_arg(poster_rows(ongoing)[0])))
    assert opening["seriesNavigation"]["hidden"] is False
    assert opening["episodes"]["placeholder"] == ""
    assert opening["browser"]["hidden"] is False and opening["detail"]["opacity"] == 0
    assert pick(app.filter("series: Ongoing"), "Ongoing Series")["subtitle"] == "Series · 2022"
    app.env["search_icon"] = "kernel"
    kernel = ui_ids(app.ui("init", ""))["searchIcon"]
    assert kernel["image"]["src"] == "search-kernel.png" and kernel["image"]["size"]["width"] == 51
    assert kernel["constraints"]["size"]["width"] == 47
    app.env["search_icon"] = ""
    assert ui_ids(app.ui("init", ""))["searchIcon"]["image"]["src"] == "search.svg"
    loading = ui_ids(app.ui("begin", session, "catalog", "Ongoing", "series", "0", "reset", "1"))
    assert loading["posterSpinner"]["hidden"] is False and loading["posterStatus"]["hidden"] is True
    assert ui_ids(ongoing)["posterSpinner"]["hidden"] is True
    movie_open = ui_ids(app.ui("begin", session, "title", card_arg(movie)))
    assert movie_open["detail"]["hidden"] is False
    assert movie_open["episodePane"]["hidden"] is True
    assert movie_open["streamPanel"]["hidden"] is False
    assert movie_open["streams"]["focus"] is True
    assert movie_open["movieIdentity"]["hidden"] is False and movie_open["moviePanel"]["hidden"] is False
    poster_dims = movie_open["moviePoster"]["constraints"]["size"]
    assert poster_dims["height"] * 2 == movie_open["detailSidebar"]["constraints"]["size"]["width"] * 3
    logo_size = movie_open["movieLogo"]["constraints"]["size"]
    assert logo_size["height"] == 106 and logo_size["width"] <= 311
    assert movie_open["movieTitle"]["text"] == MOVIE["name"] and movie_open["movieLogo"]["hidden"] is True
    assert movie_open["detailBack"]["accessibility"]["label"] == "Back to poster grid"
    movie_detail = app.ui("load", session, "title", card_arg(movie))
    stream = ui_ids(movie_detail)["streams"]["data"]["src"][0]
    assert ui_ids(movie_detail)["status"]["hidden"]
    assert ui_ids(app.ui("copy", session, stream["copy"]))["status"]["text"] == "Stream URL copied."
    assert json.loads(event.read_text()) == ["copy", SAMPLE]
    assert app.ui("alternate", session, stream["alternate"]) == {"finish": {}}
    assert json.loads(event.read_text()) == ["play", "VLC", SAMPLE]

    fallback = ui_ids(app.ui("movie-artwork", session, card_arg(movie)))
    assert fallback["movieLogo"]["hidden"] is True and fallback["moviePoster"]["image"] is None
    assert fallback["tmdbScore"]["hidden"] is True and fallback["imdbScore"]["text"] == "IMDb 8.2"
    assert fallback["movieRatings"]["constraints"]["size"]["width"] == 75
    assert requests[f"/background/medium/{MOVIE['id']}/img"] == 0
    app.env["tmdb_read_token"] = TMDB_TOKEN
    artwork_response = app.ui("movie-artwork", session, card_arg(movie))
    artwork = ui_ids(artwork_response)
    poster = Path(artwork["moviePoster"]["image"]["src"])
    assert poster.name.endswith("-poster.png")
    assert struct.unpack(">IIBB", poster.read_bytes()[16:26]) == (800, 1200, 8, 6)
    tint = artwork["movieSurface"]["background"]
    red, green, blue, alpha = bytes.fromhex(tint[1:])
    assert blue > green > red and blue - red >= 60 and alpha == 97
    assert artwork["moviePanel"]["background"] == tint[:-2] + "5A"
    assert artwork["movieLogo"]["image"]["src"].endswith(".png")
    assert artwork["tmdbScore"]["text"] == "TMDB 7.4" and artwork["imdbScore"]["text"] == "IMDb 8.2"
    assert artwork["movieRatings"]["constraints"]["size"]["width"] == 158
    assert artwork["movieIdentity"]["constraints"]["size"]["height"] == 228
    logo_frame = artwork["movieLogo"]["constraints"]
    assert logo_frame["position"] == "bottom"
    assert abs(logo_frame["size"]["width"] / logo_frame["size"]["height"] - 96 / 34) < 0.03
    narrow_logo = ui_ids(app.ui("zoom-detail", session, "1", "-1", "[]", "0", "movie", "[]", "4.8"))
    narrow_size = narrow_logo["movieLogo"]["constraints"]["size"]
    assert narrow_size["height"] < 106 and abs(narrow_size["width"] / narrow_size["height"] - 4.8) < 0.06
    app.ui("zoom-detail", session, "0", "reset", "[]", "0", "movie", "[]", "4.8")
    assert artwork["movieTitle"]["hidden"] is True and artwork["movieSurface"]["background"] != "#1B222440"
    accent = artwork_response["variables"]["sourceAccent"]
    ar, ag, ab = bytes.fromhex(accent[1:])
    assert ab > ag > ar and ab - ar >= 60
    tint_update = artwork["streams"]["data"]["modify"]["replace"]
    tinted_stream = stream | {"streamAccent.background": accent}
    assert tint_update == {"autoselect": False, "srcmap": {stream["uid"]: tinted_stream}}
    assert artwork["streams"]["select"] == "{var:activeSourceUID}" and "reload" not in artwork
    assert stream["streamAccent.background"] == "{var:sourceAccent}"
    assert ui_ids(app.ui("movie-artwork", session, card_arg(movie))) == artwork
    assert requests["/tmdb/movie/123/images?include_image_language=en,null"] == 1
    assert requests["/t/p/w780/textless.jpg"] == requests["/t/p/w500/english-logo.png"] == 1
    for unwanted in ("with-title.jpg", "landscape.jpg", "lower-ranked.jpg"):
        assert requests[f"/t/p/w780/{unwanted}"] == 0
    without_textless = card_arg({"media": {"id": "tt0045620", "name": "Without a Textless Poster",
                                               "type": "movie", "moviedb_id": 999}})
    app.ui("begin", session, "title", without_textless)
    missing = ui_ids(app.ui("movie-artwork", session, without_textless))
    assert missing["movieLogo"]["hidden"] is False and missing["moviePoster"]["image"] is None
    assert missing["movieRatings"]["hidden"] is True
    assert missing["movieIdentity"]["constraints"]["size"]["height"] == 196
    assert requests["/tmdb/movie/124/images?include_image_language=en,null"] == 1
    assert requests["/tmdb/movie/999" + TMDB_DETAIL_QUERY] == 1
    assert requests["/t/p/w780/wrong-id.jpg"] == 0
    assert requests["/t/p/w1280/still.jpg"] == requests["/t/p/w780/with-title.jpg"] == 0
    assert requests["/background/medium/tt0045620/img"] == 0
    original_env = app.env
    key_cache = Path(app.env["alfred_workflow_cache"]) / "api-key"
    cache_path = key_cache / "popped"
    cache_path.mkdir(parents=True)
    legacy_pause = "tmdb-unavailable-" + hashlib.sha256(TMDB_API_KEY.encode()).hexdigest()
    (cache_path / legacy_pause).write_text("true")
    app.env = original_env | {"alfred_workflow_cache": str(key_cache), "tmdb_read_token": TMDB_API_KEY}
    api_session = app.ui("init", "")["variables"]["session"]
    movie_with_id = json.loads(card_arg(movie))
    movie_with_id["media"].update(moviedb_id="123", imdbRating="8.6")
    hinted_card = card_arg(movie_with_id)
    imdb_requests = requests[f"/meta/movie/{MOVIE['id']}.json"]
    app.ui("begin", api_session, "title", hinted_card)
    api_artwork = ui_ids(app.ui("movie-artwork", api_session, hinted_card))
    assert Path(api_artwork["moviePoster"]["image"]["src"]).is_file()
    assert api_artwork["tmdbScore"]["text"] == "TMDB 7.4"
    assert api_artwork["imdbScore"]["text"] == "IMDb 8.6"
    assert requests[f"/meta/movie/{MOVIE['id']}.json"] == imdb_requests
    assert requests["api-key:/tmdb/movie/123" + TMDB_DETAIL_QUERY] == 1
    assert requests[f"api-key:/tmdb/find/{MOVIE['id']}?external_source=imdb_id"] == 0
    assert requests["api-key:/tmdb/movie/123/images?include_image_language=en,null"] == 0
    assert requests["/t/p/w780/textless.jpg"] == 2
    detail_card = card_arg({"media": {"id": DETAIL_ONLY_ID, "name": "Search without TMDB ID", "type": "movie"}})
    app.ui("begin", api_session, "title", detail_card)
    with_detail = ui_ids(app.ui("movie-artwork", api_session, detail_card))
    assert Path(with_detail["moviePoster"]["image"]["src"]).is_file()
    assert with_detail["imdbScore"]["text"] == "IMDb 6.8"
    assert requests[f"/meta/movie/{DETAIL_ONLY_ID}.json"] == 1
    assert requests["api-key:/tmdb/movie/1234" + TMDB_DETAIL_QUERY] == 1
    assert requests[f"api-key:/tmdb/find/{DETAIL_ONLY_ID}?external_source=imdb_id"] == 0
    app.env = original_env
    app.env["tmdb_read_token"] = ""
    print("PASS one-request TMDB details, title mismatch fallback, cached IMDb score, and v3/v4 authentication")

    rich_card = card_arg({"media": {"id": RICH_SOURCE_ID, "name": "Formatting fixture", "type": "movie"}})
    rich = ui_ids(ui_request(app, session, "title", rich_card))["streams"]["data"]["src"]
    (first, second, many, packed, dts_x, dts, cyrillic_resolution, unknown_resolution,
     web_dl, web_rip, cam, transport, dvd, hdtv, bd_rip, remux, interlaced) = rich
    assert cyrillic_resolution["streamFilename.text"] == "Clayface (2026) Rus 1080р TELESYNC ViruseProject"
    for row, quality in [
        (first, "4K · Dolby Vision · HDR · WEB-DL"), (second, "1080p · Blu-ray"),
        (packed, "4K · Dolby Vision · HDR10+ · Dolby TrueHD · Dolby Atmos · IMAX Enhanced · THX"),
        (dts_x, "1080p · HDR10 · DTS:X · Blu-ray"), (dts, "1080p · DTS"),
        (many, "720p"), (cyrillic_resolution, "1080p · Telesync"), (unknown_resolution, "Unknown"),
        (web_dl, "480p · SDR · WEB-DL"), (web_rip, "1440p · WEBRip"), (cam, "360p · CAM"),
        (transport, "Unknown"), (dvd, "DVD"),
        (hdtv, "576p · HLG · HDTV"), (bd_rip, "1080p · BDRip"),
        (remux, "4K · Blu-ray · Remux"), (interlaced, "1080i · HDTV"),
    ]:
        assert row["streamName.text"] == "" and row["streamQualityArtwork.opacity"] == 1
        assert row["streamQualityArtwork.tooltip"] == quality
        artwork_bytes = Path(row["streamQualityArtwork.image"]["src"]).read_bytes()
        assert struct.unpack(">IIBB", artwork_bytes[16:26]) == (684, 40, 8, 6)
    assert first["streamFilename.text"] == "Film.WEB-DL.2160p.DV.HDR.mkv"
    assert first["streamSize.text"] == "4.96 GB" and first["streamUsers.text"] == "36"
    assert packed["streamSize.text"] == "438.02 MB"
    assert second["streamFilename.text"] == "Other release · name.1080p.BluRay.mkv", second["streamFilename.text"]
    assert second["streamMetadataArtwork.image"] is None
    assert many["streamMetadataArtwork.tooltip"] == "BR, DK, SE"
    for row, metadata in ((first, "4.96 GB · 36 seeders · GB, CZ"), (packed, "438.02 MB"),
                          (bd_rip, "GB, FR"), (hdtv, "438.02 MB · 1234 seeders · GB, FR")):
        assert row["streamMetadataArtwork.accessibility"]["label"] == metadata
        artwork_bytes = Path(row["streamMetadataArtwork.image"]["src"]).read_bytes()
        assert struct.unpack(">IIBB", artwork_bytes[16:26]) == (780, 34, 8, 6)
    print("PASS source labels, normalized filename separators, structured filename, and optional icon metadata")

    download_card = card_arg({"media": {"id": DOWNLOAD_SOURCE_ID, "name": "Download fixture", "type": "movie"}})
    downloadable, playlist, cancelable = ui_ids(ui_request(app, session, "title", download_card))["streams"]["data"]["src"]
    download_folder = history.parent / "Downloads"
    original_history = history.read_bytes()
    original_action = event.read_bytes()
    def start_download(row):
        start = app.ui("download-start", session, row["copy"], row["sourceUID"])
        assert start["pulse"]["interval"] > 0 and start["pulse"]["now"] is True
        return start["variables"]["downloadJob"]

    job = start_download(downloadable)
    pending = app.ui("download-progress", session, "")
    pending_row = ui_ids(pending)["streams"]["data"]["modify"]["replace"]["srcmap"][downloadable["sourceUID"]]
    assert pending_row["streamDownloadFill.image"] is None
    assert "streamDownloadState.text" not in pending_row and "streamDownloadTrack.opacity" not in pending_row
    launcher = app.directory / UI_PACKAGE / "run"
    with subprocess.Popen([launcher, "ui", "download", session, downloadable["copy"], "Fallback.mkv", job],
                          cwd=launcher.parent, env=app.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as transfer:
        observed = None
        deadline = monotonic() + 8
        while transfer.poll() is None and monotonic() < deadline:
            poll = app.ui("download-progress", session, "")
            changes = poll.get("update", {}).get("ids", {})
            replacements = changes.get("streams", {}).get("data", {}).get("modify", {}).get("replace", {}).get("srcmap", {})
            row = replacements.get(downloadable["sourceUID"], {})
            if row.get("streamDownloadFill.image"):
                observed = row
                break
            sleep(0.12)
        output, errors = transfer.communicate(timeout=9)
        assert transfer.returncode == 0 and output.strip() == b"{}" and not errors
        assert observed is not None and observed["streamDownloadState.text"].isdigit(), observed
        assert 0 < int(observed["streamDownloadState.text"]) < 100
        assert observed["streamDownloadTrack.opacity"] == 1
        fill_image = Path(observed["streamDownloadFill.image"]["src"]).read_bytes()
        assert struct.unpack(">II", fill_image[16:24]) == (4096, 2)
    for index, name in enumerate(("Fixture video.mkv", "Fixture video (2).mkv")):
        if index:
            job = start_download(downloadable)
            assert app.ui("download", session, downloadable["copy"], "Fallback.mkv", job) == {}
        saved = app.ui("download-progress", session, "")
        assert "status" not in ui_ids(saved) and saved["update"]["relayout"] is False
        assert saved["pulse"]["interval"] == 0
        cleared = ui_ids(saved)["streams"]["data"]["modify"]["replace"]["srcmap"][downloadable["sourceUID"]]
        assert cleared["streamDownloadFill.image"] is None and cleared["streamDownloadState.text"] == ""
        assert "finish" not in saved and (download_folder / name).read_bytes() == DOWNLOAD_BYTES
    job = start_download(playlist)
    assert app.ui("download", session, playlist["copy"], "Misleading.mkv", job) == {}
    skipped = app.ui("download-progress", session, "")
    assert "status" not in ui_ids(skipped) and skipped["pulse"]["interval"] == 0
    started = app.ui("download-toggle", session, cancelable["copy"], cancelable["sourceUID"])
    cancel_job = started["variables"]["downloadJob"]
    assert cancel_job
    assert app.ui("download-start", session, cancelable["copy"], cancelable["sourceUID"]) == {
        "variables": {"downloadJob": ""},
    }
    with subprocess.Popen([launcher, "ui", "download", session, cancelable["copy"], "Fallback.mkv", cancel_job],
                          cwd=launcher.parent, env=app.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as transfer:
        active = {}
        deadline = monotonic() + 3
        while transfer.poll() is None and monotonic() < deadline:
            changes = app.ui("download-progress", session, "").get("update", {}).get("ids", {})
            replacements = changes.get("streams", {}).get("data", {}).get("modify", {}).get("replace", {}).get("srcmap", {})
            active = replacements.get(cancelable["sourceUID"], {})
            if active.get("streamDownloadFill.image"):
                break
            sleep(0.1)
        assert active["streamDownloadButton.image"]["src"] == "source-cancel.svg"
        assert active["streamDownloadButton.accessibility"]["label"] == "Cancel download"
        reopened_session = app.ui("init", "")["variables"]["session"]
        reopened = ui_request(app, reopened_session, "title", download_card)
        reopened_rows = ui_ids(reopened)["streams"]["data"]["src"]
        active_row = reopened_rows[2]
        assert active_row["sourceUID"] != cancelable["sourceUID"] and active_row["sourceKey"] == cancelable["sourceKey"]
        assert active_row["streamDownloadFill.image"] == active["streamDownloadFill.image"]
        assert active_row["streamDownloadButton.image"]["src"] == "source-cancel.svg"
        assert reopened["pulse"]["interval"] > 0
        assert "streamDownloadButton.image" not in reopened_rows[0]
        revision = app.ui("download-progress", reopened_session, "")["variables"]["downloadRevision"]
        canceled = app.ui("download-toggle", reopened_session, active_row["copy"], active_row["sourceUID"])
        assert canceled == {"variables": {"downloadJob": ""}}
        output, errors = transfer.communicate(timeout=2)
        assert transfer.returncode == 0 and output.strip() == b"{}" and not errors
    canceled_status = app.ui("download-progress", reopened_session, revision)
    assert "status" not in ui_ids(canceled_status) and canceled_status["update"]["relayout"] is False
    restored = ui_ids(canceled_status)["streams"]["data"]["modify"]["replace"]["srcmap"][active_row["sourceUID"]]
    assert restored["streamDownloadFill.image"] is None and "streamDownloadButton.image" not in restored
    assert len(list(download_folder.iterdir())) == 2
    assert history.read_bytes() == original_history and event.read_bytes() == original_action
    assert requests["/fixture-download/redirect"] == requests["/fixture-download/video"] == 2
    print("PASS green download progress, restored across fresh sessions, cancellation, redirects, and playlist rejection")

    series_title = card_arg(series)
    series_open = ui_ids(app.ui("begin", session, "title", series_title))
    assert series_open["movieSurface"]["hidden"] is False and series_open["movieIdentity"]["hidden"] is True
    assert app.ui("movie-artwork", session, card_arg(movie)) == {}
    assert series_open["episodePane"]["hidden"] is False
    assert series_open["detailRight"]["constraints"]["insets"] == dict.fromkeys(("top", "bottom", "left", "right"), 0)
    assert series_open["seriesNavigation"]["constraints"]["position"] == "bottom"
    assert series_open["episodeHero"]["constraints"]["region"] == "top"
    assert series_open["seriesPreviewName"]["text"] == SERIES["name"]
    assert series_open["seasonControl"]["constraints"]["position"] == "topright"
    assert series_open["episodePreview"]["hidden"] is False
    assert series_open["streamPanel"]["hidden"] is True
    series_detail = ui_request(app, session, "title", series_title)
    details = ui_ids(series_detail)
    assert details["seasonSummary"]["text"] == "2 episodes"
    assert series_detail["variables"]["episodeCount"] == "2"
    assert details["seriesNavigation"]["constraints"]["size"]["height"] == 138
    assert all(key not in series_open and key not in details for key in ("seriesTitle", "seriesFacts", "seriesLogo"))
    app.env["tmdb_read_token"] = TMDB_TOKEN
    tv_artwork = ui_ids(app.ui("movie-artwork", session, series_title))
    assert tv_artwork["seriesPreviewLogo"]["hidden"] is False
    assert tv_artwork["seriesPreviewFacts"]["text"] == "TV Show · Comedy"
    assert tv_artwork["seriesPreviewRating"]["text"] == "TV-14"
    studio = tv_artwork["seriesStudioLogo"]
    assert studio["hidden"] is False and studio["tooltip"] == "NBC"
    assert Path(studio["image"]["src"]).read_bytes().startswith(b"\x89PNG")
    assert tv_artwork["seriesCastLine"]["hidden"] is False
    assert tv_artwork["seriesPreviewCast"]["text"] == "Steve Carell"
    assert Path(tv_artwork["seriesPreviewWash"]["image"]["src"]).is_file()
    assert Path(tv_artwork["moviePoster"]["image"]["src"]).is_file()
    assert "seriesNavigation" not in tv_artwork
    live_rail = tv_artwork["liveEpisodeRail"]
    assert live_rail["focus"] is True and live_rail["opacity"] == 0
    ready_url = Path(live_rail["src"]).as_uri() + "#ready/0/1"
    ready = app.ui("episode-rail-begin", session, ready_url, series_title,
                   series_detail["variables"]["requestedEpisode"], "1", "12", "0", "preview", "false")
    assert ui_ids(ready)["seriesNavigation"]["hidden"] is True
    assert ui_ids(ready)["liveEpisodeRail"]["opacity"] == 1
    assert ready["update"]["relayout"] is False
    episode_patches = tv_artwork["episodes"]["data"]["modify"]["replace"]["srcmap"]
    frost_files = [Path(row["episodeFrost.image"]["src"]) for row in episode_patches.values()]
    assert len(set(frost_files)) == 2
    assert all(path.read_bytes().startswith(b"\x89PNG") for path in frost_files)
    assert tv_artwork["moviePanel"]["background"] == tv_artwork["movieSurface"]["background"][:-2] + "FF"
    assert requests["/tmdb/tv/456" + TMDB_SERIES_QUERY] == 1
    reopened = ui_request(app, session, "title", series_title)
    reopen_ids = ui_ids(reopened)
    assert reopen_ids["episodes"]["data"]["src"] and reopen_ids["episodeRuntime"]["text"] == ""
    ready_url = Path(reopen_ids["liveEpisodeRail"]["src"]).as_uri() + "#ready/0/1"
    preview_entry = reopened["variables"]["requestedEpisode"]
    assert "browser" not in reopen_ids and reopened["variables"]["seriesOpening"] == "true"
    assert "focus" not in reopen_ids["liveEpisodeRail"]
    revealed = app.ui("episode-rail-begin", session, ready_url, series_title, preview_entry,
                      "1", "12", "0", "preview", "true")
    assert ui_ids(revealed)["browser"]["hidden"] is True and ui_ids(revealed)["detail"]["opacity"] == 1
    assert ui_ids(revealed)["liveEpisodeRail"] == {"focus": True, "opacity": 1}
    with_runtime = ui_ids(app.ui("episode-rail-load", session, ready_url, series_title, preview_entry, "1"))
    assert with_runtime["episodeRuntime"]["text"] == "23m"
    assert app.ui("episode-rail-load", session, ready_url, series_title, preview_entry, "1") == {}
    assert requests["/tmdb/tv/456/season/1"] == 1
    app.env["tmdb_read_token"] = ""
    assert series_detail["variables"]["seasonNumber"] == "1"
    assert json.loads(series_detail["variables"]["seasons"]) == [1, 2]
    seasons = series_detail["variables"]["seasons"]
    still_path = series_detail["variables"]["episodeStillPath"]
    menu = app.ui("season-menu", session, "[0,1,2]", "1", "1", still_path)
    choices = ui_ids(menu)["seasonChoices"]
    assert ui_ids(menu)["seasonOverlay"]["hidden"] is False and choices["select"] == "1"
    assert ui_ids(menu)["seasonMenu"]["constraints"]["size"] == {"height": 97, "width": 195}
    frost = Path(ui_ids(menu)["seasonMenuFrost"]["image"]["src"])
    assert struct.unpack(">II", frost.read_bytes()[16:24]) == (390, 194)
    assert app.ui("episode-up", session, "true") == {}
    assert app.ui("series-focus", session, "back", "series") == {}
    assert app.ui("episode-up", session, "false")["functions"]["ids"]["episodes"] == "selectup"
    assert [(item["seasonChoiceText.text"], item["number"]) for item in choices["data"]["src"]] == [
        ("Season 1", "1"), ("Season 2", "2"),
    ]
    dismissed = app.ui("back", session, "12", "2", "series", "preview", "true")
    assert ui_ids(dismissed)["seasonOverlay"]["hidden"] is True and ui_ids(dismissed)["season"]["focus"]
    episodes = details["episodes"]["data"]["src"]
    assert [item["uid"] for item in episodes] == [ep["id"] for ep in EPISODES[:2]]
    assert "streams" not in details
    assert details["episodePreviewFacts"]["text"] == "EPISODE 1"
    assert details["episodeReleaseMonth"]["text"] == "MAR"
    assert details["episodeReleaseDay"]["text"] == "24"
    assert details["episodeRuntime"]["text"] == ""
    assert details["episodeSynopsisLine0"]["text"] == "The branch meets a documentary crew."
    assert details["episodeSynopsisLine4"]["text"] == ""
    pilot_still = Path(details["episodeThumb"]["image"]["src"])
    original = Path(series_detail["variables"]["episodeStillPath"])
    assert original.name.startswith("episode-still-") and original.read_bytes()[:2] == b"\xff\xd8"
    dimensions = subprocess.check_output(["sips", "-g", "pixelWidth", str(original)], text=True)
    assert "pixelWidth: 1080" in dimensions
    assert pilot_still.name.startswith("episode-frost-") and pilot_still.read_bytes().startswith(b"\x89PNG")
    enlarged = ui_ids(app.ui("zoom-detail", session, "1", "+1", "[]", "0", "series", seasons, "", str(original), "true", "2"))
    assert enlarged["episodeThumb"]["image"]["src"] != str(pilot_still)
    assert enlarged["seasonMenuFrost"]["image"]["src"] != str(frost)
    assert enlarged["seriesNavigation"]["constraints"]["size"]["height"] == 138
    app.ui("zoom-detail", session, "2", "reset", "[]", "0", "series", "[]", "", str(original))
    mark = app.ui("mark", session, episodes[0]["entry"], series_title, "1")
    assert ui_ids(mark)["episodes"]["data"]["src"][0]["episodeMark.hidden"] is False
    second = ui_request(app, session, "episode", series_title, episodes[1]["entry"], episodes[0]["entry"])
    assert "streams" not in ui_ids(second)
    assert ui_ids(second)["episodePreviewTitle"]["text"] == "Diversity Day"
    assert ui_ids(second)["episodeThumb"]["image"]["src"] != str(pilot_still)
    first, second = (entry["entry"] for entry in episodes)
    moved = app.ui("begin", session, "episode", series_title, second, first)
    assert moved["variables"]["requestedEpisode"] == second
    assert ui_ids(moved)["streamPanel"]["hidden"] is True
    assert "episodeThumb" not in ui_ids(moved) and "episodeStillPath" not in moved["variables"]
    returned = app.ui("begin", session, "episode", series_title, first, second)
    assert returned["variables"]["requestedEpisode"] == first
    assert app.ui("load", session, "episode", series_title, second) == {}
    assert ui_ids(app.ui("load", session, "episode", series_title, first))["episodeThumb"]["image"]["src"] == str(pilot_still)
    opened = app.ui("begin", session, "open-streams", series_title, first)
    assert ui_ids(opened)["streamPanel"]["hidden"] is False and ui_ids(opened)["episodePreview"]["hidden"] is True
    files = app.ui("load", session, "open-streams", series_title, first)
    chosen = ui_ids(files)["streams"]["data"]["src"][0]
    assert ui_ids(app.ui("copy", session, chosen["copy"]))["status"]["text"] == "Stream URL copied."
    assert app.ui("play", session, chosen["play"]) == {"finish": {}}
    assert json.loads(event.read_text()) == ["play", "IINA", SAMPLE]
    files_back = app.ui("back", session, "12", "2", "series", "streams", "false")
    assert ui_ids(files_back)["episodePreview"]["hidden"] is False
    assert ui_ids(files_back)["liveEpisodeRail"]["focus"] and "episodes" not in ui_ids(files_back)
    assert "browser" not in ui_ids(files_back)
    assert app.ui("load", session, "open-streams", series_title, first) == {}
    assert app.ui("begin", session, "cycle-season", series_title, "[0,1]", "1", "1") == {}
    assert app.ui("begin", session, "season", series_title, "0", "1") == {}
    to_second = (series_title, "[0,1,2]", "1", "-1")
    to_regular = (series_title, "[0,1,2]", "2", "1")
    assert app.ui("begin", session, "cycle-season", *to_second)["variables"]["seasonCycleNumber"] == "2"
    assert app.ui("begin", session, "cycle-season", *to_regular)["variables"]["seasonCycleNumber"] == "1"
    assert app.ui("load", session, "cycle-season", *to_second) == {}
    assert app.ui("load", session, "cycle-season", *to_regular)["variables"]["seasonNumber"] == "1"
    cycled = ui_request(app, session, "cycle-season", *to_second)
    assert cycled["variables"]["episodeCount"] == "1"
    assert ui_ids(cycled)["seasonText"]["text"] == "Season 2"
    assert ui_ids(cycled)["episodes"]["select"] == EPISODES[3]["id"]
    assert ui_ids(cycled)["episodeThumb"]["image"]["type"] == "symbol"
    app.env["tmdb_read_token"] = TMDB_TOKEN
    second_season = ui_ids(cycled)["episodes"]["data"]["src"][0]["entry"]
    restored = ui_request(app, session, "episode", series_title, second_season, "")
    assert ui_ids(restored)["episodeThumb"]["image"]["type"] == "file"
    assert requests["/t/p/original/episode-still.jpg"] == 1
    assert requests["/t/p/original/wrong-episode.jpg"] == 0
    resumed_from_special = ui_request(app, session, "title", card_arg({"media": SERIES, "resume": EPISODES[2]}))
    assert resumed_from_special["variables"]["seasonNumber"] == "1"
    assert ui_ids(app.ui("back", session))["browser"]["hidden"] is False
    assert app.ui("load", session, "season", series_title, "0", "1") == {}
    app.ui("begin", session, "open-streams", series_title, first)
    find_title = app.ui("back-to-search", session, "12", "2")
    assert ui_ids(find_title)["browser"]["hidden"] is False
    assert ui_ids(find_title)["detail"]["hidden"] is True
    assert ui_ids(find_title)["search"]["focus"] is True
    assert ui_ids(find_title)["posterTile2"]["border"]["width"] == 0
    assert not {"gridIndex", "page"} & find_title["variables"].keys()
    assert app.ui("load", session, "open-streams", series_title, first) == {}
    recent_ui = ui_request(app, session, "catalog", "", "recent", "0", "reset")
    recent = poster_rows(recent_ui)
    assert recent[0]["media"]["id"] == SERIES["id"] and recent[0]["resume"]["id"] == EPISODES[0]["id"]
    assert any(row["media"]["id"] == MOVIE["id"] for row in recent)
    menu = recent_ui["replace"]["ids"]["posterPointer"]["menu"]
    assert menu[0]["text"] == "Remove from Recently Watched"
    assert menu[0]["action"]["args"][4] == "{value:posterPointer.selected.entry}"
    recent_footer = ui_ids(app.ui("begin", session, "catalog", "", "recent", "0", "reset", "1"))
    assert recent_footer["historyBrowseFooter"]["hidden"] is False
    assert recent_footer["standardBrowseFooter"]["hidden"] is True
    movies_footer = ui_ids(app.ui("begin", session, "catalog", "", "movie", "0", "reset", "1"))
    assert movies_footer["historyBrowseFooter"]["hidden"] is True
    assert movies_footer["standardBrowseFooter"]["hidden"] is False
    first_tile = recent_ui["replace"]["ids"]["posters"]["components"][0]
    delete = next(key["action"] for key in first_tile["shortcuts"] if key["shortcut"] == "⌘⌫")
    assert json.loads(delete["args"][4]) == recent[0] and delete["args"][-1] == "{var:category}"
    assert app.ui("history", session, "remove", card_arg(movie), "", "0", "1", "0", "recent") == {}
    assert app.ui("history", session, "remove", card_arg(recent[0]), "", "0", "1", "0", "movie") == {}
    before = json.loads(history.read_bytes())
    season_marks = app.ui("mark-season", session, first, series_title, "1")
    assert all(row["episodeMark.hidden"] is False for row in ui_ids(season_marks)["episodes"]["data"]["src"])
    all_marks = json.loads(history.read_bytes())["watched"]
    assert set(all_marks) == {EPISODES[0]["id"], EPISODES[1]["id"]}
    assert all_marks[EPISODES[0]["id"]] == before["watched"][EPISODES[0]["id"]]
    reduced = app.ui("history", session, "remove", card_arg(recent[0]), "", "0", "1", "0", "recent")
    assert [row["media"]["id"] for row in poster_rows(reduced)] == [MOVIE["id"]]
    assert json.loads(history.read_bytes())["watched"] == all_marks
    app.ui("history", session, "clear-marks", "", "", "0", "1", "0")
    data = json.loads(history.read_bytes())
    assert data["watched"] == {} and [row["media"]["id"] for row in data["recent"]] == [MOVIE["id"]]
    app.ui("mark-season", session, first, series_title, "1")
    data = app.ui("history", session, "clear-recent", "", "", "0", "1", "0")
    assert not poster_rows(data)
    assert set(json.loads(history.read_bytes())["watched"]) == set(all_marks)
    app.env["tmdb_read_token"] = TMDB_TOKEN
    assert app.ui("movie-trailer", session, card_arg(movie)) == {
        "open": {"type": "url", "src": "https://www.youtube.com/watch?v=Rn89Ab3-X0Q"},
    }
    tmdb_movie = card_arg({"media": {"id": DETAIL_ONLY_ID, "name": "Trailer fixture", "type": "movie"}})
    assert app.ui("movie-trailer", session, tmdb_movie) == {
        "open": {"type": "url", "src": "https://www.youtube.com/watch?v=ABC456abc78"},
    }
    missing = card_arg({"media": {"id": "tt1234567", "name": "A & B / Film", "type": "movie",
                                   "releaseInfo": "2001-02-03"}})
    fallback = urlsplit(app.ui("movie-trailer", session, missing)["open"]["src"])
    assert (fallback.scheme, fallback.netloc, fallback.path) == ("https", "www.youtube.com", "/results")
    assert parse_qs(fallback.query) == {"search_query": ["A & B / Film 2001 trailer"]}
    assert app.ui("movie-trailer", session, series_title) == {}
    print("PASS YouTube trailers from Cinemeta and TMDB, and movie-title search fallback")
    print("PASS native history removal, independent clear and reset, and marking one season")
    print("PASS native title, season, episode, stream, playback, copy, watch marks, and back routes")


def check_fixture(app, event, requests):
    home = app.filter()
    recent_query = app.navigate(pick(home, "Recently Watched"))
    assert "Charade" not in [row["title"] for row in app.filter(recent_query)]
    trending_query = app.navigate(pick(home, "Trending Movies"))
    assert pick(app.filter(trending_query + " | char"), "Charade")
    matches = app.filter("Q & / stop? :: ü")
    assert pick(matches, "Charade") and pick(matches, "The Office")
    assert requests["/catalog/movie/all/search=Q%20%26%20%2F%20stop%3F%20%3A%3A%20%C3%BC.json"]

    movie = pick(matches, "Charade")
    movie_query = app.navigate(movie)
    movie_rows = app.filter(movie_query)
    assert len([row for row in movie_rows if "mods" in row]) == 1
    stream = pick(movie_rows, "HD sample")
    assert app.notice(stream, "alt") == "Stream URL copied."
    assert json.loads(event.read_text()) == ["copy", SAMPLE]
    assert "Charade" not in [row["title"] for row in app.filter(recent_query)]
    app.env["media_player"] = "Missing Player"
    assert app.notice(stream) == "Player unavailable."
    assert "Charade" not in [row["title"] for row in app.filter(recent_query)]
    app.env["media_player"] = "IINA"
    assert app.notice(stream) == ""
    assert json.loads(event.read_text()) == ["play", "IINA", SAMPLE]
    assert pick(app.filter(recent_query), "Charade")
    assert app.notice(stream, "cmd") == ""
    assert json.loads(event.read_text()) == ["play", "VLC", SAMPLE]
    assert app.navigate(pick(movie_rows, "Back")) == "Q & / stop? :: ü"
    assert requests[f"{ADDON}/manifest.json?ticket={MARKER}"] == 1

    series = pick(matches, "The Office")
    seasons_query = app.navigate(series)
    seasons = app.filter(seasons_query)
    assert "Specials" not in [row["title"] for row in seasons]
    season_query = app.navigate(pick(seasons, "Season 1"))
    episode_rows = app.filter(season_query)
    episode = pick(episode_rows, "S01E01 · Pilot")
    assert episode["subtitle"] == "Unwatched · 2005-03-24"
    assert app.navigate(episode, "alt") == season_query
    assert pick(app.filter(season_query), "S01E01 · Pilot")["subtitle"] == "Watched · 2005-03-24"
    unwatched = app.filter(app.navigate(pick(app.filter(season_query), "Show Unwatched Only")))
    assert all("Pilot" not in row["title"] for row in unwatched)
    app.navigate(pick(app.filter(season_query), "Mark Season as Watched"))
    assert pick(app.filter(seasons_query), "Season 1")["subtitle"] == "2 of 2 watched"
    episode_query = app.navigate(episode)
    episode_streams = app.filter(episode_query)
    assert app.notice(pick(episode_streams, "HD sample")) == ""
    assert pick(app.filter(recent_query), "The Office › S01E01 · Pilot")
    assert app.navigate(pick(episode_streams, "Mark as Unwatched")) == episode_query
    assert pick(app.filter(season_query), "S01E01 · Pilot")["subtitle"] == "Unwatched · 2005-03-24"
    assert requests[f"{ADDON}/stream/series/tt0386676:1:1.json?ticket={MARKER}"] >= 1

    unsupported = app.filter(app.navigate(pick(app.filter(season_query), "S01E02 · Diversity Day")))
    assert "require" in pick(unsupported, "No direct streams available")["subtitle"]
    next_episode = pick(app.filter(app.navigate(pick(seasons, "Season 2"))), "S02E01 · The Dundies")
    empty = app.filter(app.navigate(next_episode))
    assert "returned no sources" in pick(empty, "No direct streams available")["subtitle"]
    for ticket in (Path(app.env["alfred_workflow_cache"]) / "popped").glob("streams-*"):
        os.utime(ticket, (1, 1))
    assert "expired" in app.notice(stream)

    recent = app.filter(recent_query)
    app.navigate(pick(recent, "Charade"), "alt")
    assert all(row["title"] != "Charade" for row in app.filter(recent_query))
    clear = app.filter(app.navigate(pick(recent, "Clear History…")))
    app.navigate(pick(clear, "Clear Recently Watched"))
    app.navigate(pick(clear, "Clear Watched Episode Marks"))
    assert all("Pilot" not in row["title"] for row in app.filter(recent_query))
    assert pick(app.filter(seasons_query), "Season 1")["subtitle"] == "0 of 2 watched"

    app.env["addon_manifest"] = f"{app.env['POPPED_TEST_CATALOG']}/missing/manifest.json?ticket={MARKER}"
    failure = pick(app.filter(movie_query), "Streams unavailable")
    assert "HTTP 404" in failure["subtitle"]
    print("PASS fixture manifest, URL encoding, stream filtering and expiry, player/copy handoffs, watch state, and failure handling")


def check_nuvio_support(app, event, requests):
    session = app.ui("init", "")["variables"]["session"]
    sample = "https://interactive-examples.mdn.mozilla.net/media/cc0-videos/flower.mp4"
    movie = card_arg({"media": MOVIE})
    series = card_arg({"media": SERIES})

    def sources(scope, *args):
        return ui_ids(ui_request(app, session, scope, *args))["streams"]["data"]["src"]

    movie_sources = sources("title", movie)
    clip = next(row for row in movie_sources if "Nuvio · Nuvio Sample" in row["streamFilename.text"])
    assert any("Stremio" in row["streamFilename.text"] for row in movie_sources)
    assert app.ui("play", session, clip["play"]) == {"finish": {}}
    assert json.loads(event.read_text()) == ["play", "IINA", sample]

    base = app.env["POPPED_TEST_CATALOG"]
    app.env["nuvio_repository"] = f"{base}/nuvio/manifest.json"
    app.env["nuvio_provider_ids"] = "fixture"
    movie_sources = sources("title", movie)
    assert any("Nuvio · Fixture · Movie" in row["streamFilename.text"] for row in movie_sources)
    assert any("Stremio" in row["streamFilename.text"] for row in movie_sources)
    catalog_movie = card_arg({"media": {"id": DETAIL_ONLY_ID, "name": "Catalog ID fixture", "type": "movie",
                                       "imdbRating": "6.8"}})
    assert any("Nuvio · Fixture · Movie 1234" in row["streamFilename.text"]
               for row in sources("title", catalog_movie))
    preview = ui_request(app, session, "title", series)
    episode = preview["variables"]["requestedEpisode"]
    episode_sources = sources("open-streams", series, episode)
    clip = next(row for row in episode_sources if "Nuvio · Fixture · Episode 1:1" in row["streamFilename.text"])
    assert app.ui("play", session, clip["play"]) == {"finish": {}}
    assert json.loads(event.read_text()) == ["play", "IINA", sample]
    assert requests["/nuvio/video.json?id=1234"] == 1
    assert requests["/nuvio/video.json?id=2316"] == 1
    assert requests["/nuvio/unexpected.js"] == 0

    app.env["nuvio_repository"] = f"{base}/nuvio/missing.json"
    assert all("Stremio" in row["streamFilename.text"] for row in sources("title", movie))
    app.env["addon_manifest"] = f"{base}/nuvio/missing-stremio"
    app.env["nuvio_repository"] = f"{base}/nuvio/manifest.json"
    assert all("Nuvio · Fixture" in row["streamFilename.text"] for row in sources("title", movie))
    print("PASS Nuvio repository, provider fetch, movie and episode playback handoffs, and Stremio failure isolation")


def main(offline, package_path):
    with tempfile.TemporaryDirectory(prefix="popped-verification-") as directory:
        temp = Path(directory)
        packaged = temp / "archive"
        info = unpack(package_path, packaged)
        assert {field["variable"] for field in info["userconfigurationconfig"]} == {
            "addon_manifest", "media_player", "alternate_player", "tmdb_read_token", "search_icon", "default_media_type",
            "selection_sound", "nuvio_repository", "nuvio_provider_ids", "nuvio_hosts", "nuvio_real_debrid_key",
        }
        startup = next(field for field in info["userconfigurationconfig"] if field["variable"] == "default_media_type")
        assert startup["config"] == {"default": "movie", "pairs": [["Movies", "movie"], ["Series", "series"]]}
        nuvio = next(field for field in info["userconfigurationconfig"] if field["variable"] == "nuvio_repository")
        assert nuvio["config"]["default"] == ""
        debrid = next(field for field in info["userconfigurationconfig"] if field["variable"] == "nuvio_real_debrid_key")
        assert debrid["config"]["default"] == ""
        sound = info["userconfigurationconfig"][-1]
        assert sound["variable"] == "selection_sound"
        assert sound["config"] == {"default": "off", "pairs": [["Off", "off"], ["On", "on"]]}
        objects = {obj["uid"]: obj for obj in info["objects"]}
        assert set(objects) == {uid("popped-keyword"), uid("browser")}
        assert info["bundleid"] == "local.alfred.popped"
        assert info["name"] == "Popped"
        assert info["createdby"] == "Emilio Ayala"
        assert objects[uid("popped-keyword")]["config"]["keyword"] == "popped"
        assert info["connections"][uid("popped-keyword")][0]["destinationuid"] == uid("browser")
        assert objects[uid("browser")]["config"] == {"path": UI_PACKAGE, "launchmode": 0, "stackview": False}
        layout = json.loads((packaged / UI_PACKAGE / "ui.json").read_text())
        assert layout["bundleid"] == info["bundleid"] and layout["window"]["blur"] is True
        assert layout["window"]["borderless"] is True and layout["window"]["root"]["background"] is None
        assert layout["variablesconfig"]["nuvio_repository"] == {"src": "variable", "scriptenv": True}
        assert layout["variablesconfig"]["nuvio_real_debrid_key"] == {"src": "variable", "scriptenv": True}
        assert layout["variablesconfig"]["selection_sound"] == {"src": "variable", "scriptenv": True}
        assert layout["variablesconfig"]["default_media_type"] == {"src": "variable", "scriptenv": True}
        assert layout["variablesconfig"]["tmdb_read_token"] == {"src": "variable", "scriptenv": True}
        def components(node):
            yield node
            for child in node.get("components", []):
                yield from components(child)
        ui = {node.get("id"): node for node in components(layout["window"]["root"])}
        assert ui["search"]["placeholder"] == "" and ui["search"]["accessibility"]["label"] == "Search titles"
        assert ui["searchIcon"]["image"] == {"type": "file", "src": "search.svg", "size": {"width": 21}}
        assert ui["posterSpinner"]["constraints"]["size"] == {"width": 22, "height": 22}
        assert ui["posterSpinner"]["hidden"] and "couldn’t start" in ui["posterStatus"]["text"]
        assert ui["posterCaptionDetail"]["opacity"] < 1
        svg = (packaged / UI_PACKAGE / "search.svg").read_text()
        assert ui["search"].get("background") is None and ui["searchbar"].get("background") is None
        assert [event["triggers"] for event in ui["search"]["events"]] == ["changed"]
        assert 'stroke="#FFFFFF"' in svg
        assert 'cx="11" cy="11" r="8"' in svg and 'm21 21-4.34-4.34' in svg
        assert ui["categoryIcon"]["constraints"]["insets"]["left"] == 16
        assert ui["categoryIcon"]["image"]["src"] == "film.svg"
        assert ui["categoryChevrons"]["constraints"]["insets"]["right"] == 15
        assert ui["category"]["events"][0]["triggers"] == "actioned"
        assert ui["categoryOverlay"]["hidden"]
        assert ui["historyBrowseFooter"]["hidden"] and not ui["standardBrowseFooter"].get("hidden", False)
        assert [child["id"] for child in ui["standardBrowseFooter"]["components"]] == ["browseKeys"]
        history_menu = ui["manageHistory"]["events"][0]["action"]["src"]["popupmenu"]["menu"]
        for item, operation in zip(history_menu, ("clear-recent", "clear-marks"), strict=True):
            controls = {
                node.get("id"): node for node in components(item["action"]["src"]["sheet"]["root"])
            }
            assert controls["historyCancel"]["focus"]
            assert controls["historyConfirm"]["events"][0]["action"][1]["args"][3] == operation
        assert ui["episodes"]["menu"][1]["text"] == "Mark Season as Watched"
        assert [child["id"] for child in ui["categoryMenu"]["components"][1]["components"]] == [
            "categoryRow-movie", "categoryRow-series", "categoryRow-recent",
        ]
        assert {entry["shortcut"] for entry in ui["categoryGroup"]["shortcuts"]} >= {"↩", "␣", "↓"}
        assert {event["triggers"] for event in ui["detailBack"]["events"]} == {"mousedown"}
        assert ui["movieSummary"]["opacity"] == 0.8
        assert ui["movieIdentity"]["constraints"]["insets"] == {"left": 40, "right": 40, "bottom": 52}
        assert {"streamTitle", "reload"}.isdisjoint(ui)
        assert "background" not in ui["detailRight"]
        assert ui["episodePreview"]["components"][0]["id"] == "episodeHero"
        assert [part["id"] for part in ui["episodeHero"]["components"][:2]] == ["episodeThumb", "seriesPreviewWash"]
        assert any(binding["shortcut"] == "⌘R" for binding in ui["streamPanel"]["shortcuts"])
        assert ui["detailBack"]["focusable"] is False and ui["backIcon"]["type"] == "imageview"
        assert ui["backIcon"]["image"] == {"type": "file", "src": "back-chevron.svg", "size": {"width": 10}}
        assert ui["detailBack"]["constraints"]["size"] == {"width": 42, "height": 42}
        assert {event["triggers"] for event in ui["episodes"]["events"]} == {"changed", "actioned"}
        assert ui["episodes"]["cell"]["root"]["components"][0]["constraints"]["insets"]["right"] == 8
        assert ui["seasonControl"]["constraints"]["position"] == "topright"
        assert set(child.get("id") for child in ui["paging"]["components"]) == {"previous", "next"}
        assert ui["previous"]["text"] == "⌘← Previous Page" and ui["next"]["text"] == "⌘→ Next Page"
        browse_shortcuts = {binding["shortcut"]: binding["action"] for binding in ui["browser"]["shortcuts"]}
        for key, button_id in (("⌘←", "previous"), ("⌘→", "next")):
            assert browse_shortcuts[key] == ui[button_id]["events"][0]["action"]
        assert {"⌘[", "⌘]"}.isdisjoint(browse_shortcuts)
        assert browse_shortcuts["⌘K"] == ui["movieFeedPicker"]["events"][0]["action"]
        detail_shortcuts = {binding["shortcut"] for binding in ui["detail"]["shortcuts"]}
        assert {"⌘-", "⌘+", "⌘=", "⌘⇧+", "⌘⇧=", "⌘0"} <= browse_shortcuts.keys() & detail_shortcuts
        assert detail_shortcuts.isdisjoint({"⌘[", "⎋", "⌘K"})
        assert {"⌘↑", "⌘↓"} <= detail_shortcuts
        for list_id in ("episodes", "streams"):
            container = next(
                node for node in components(layout["window"]["root"])
                if any(child.get("id") == list_id for child in node.get("components", []))
            )
            list_shortcuts = {binding["shortcut"] for binding in container["shortcuts"]}
            if list_id == "episodes":
                right = next(binding["action"] for binding in container["shortcuts"] if binding["shortcut"] == "→")
                assert right == {"type": "json", "src": {}}
            else:
                assert "→" not in list_shortcuts
            assert {"↑", "↓", "←", "↩"} <= list_shortcuts
        assert {entry["shortcut"] for entry in ui["seasonMenu"]["shortcuts"]}.isdisjoint({"⎋", "←"})
        rail = (packaged / UI_PACKAGE / "episode-rail.html").read_text()
        assert "ArrowLeft: () => report('go-back')" in rail and "ArrowRight: () => {}" in rail
        assert "focus-season" in rail and "focus-back" not in rail
        assert "select(@SELECTED@, true, false);" in rail
        assert ui["browseKeys"]["text"].startswith("⌘L Search   ·   ⌘↑/⌘↓ Switch Media")
        assert ui["historyBrowseKeys"]["text"] == ui["browseKeys"]["text"]
        browse_search = next(binding["action"] for binding in ui["browser"]["shortcuts"] if binding["shortcut"] == "⌘L")
        detail_search = next(binding["action"] for binding in ui["detail"]["shortcuts"] if binding["shortcut"] == "⌘L")
        assert browse_search["args"] == ["ui", "browser-focus", "{var:session}", "search", "{var:gridIndex}"]
        assert detail_search["args"] == ["ui", "back-to-search", "{var:session}", "{var:gridCount}", "{var:gridIndex}"]
        assert "credits" not in json.dumps(layout).lower()
        assert ui["categoryMenu"]["constraints"]["size"]["width"] == ui["categoryGroup"]["constraints"]["size"]["width"]
        assert ui["browseKeys"]["opacity"] == 0.80 and ui["paging"].get("opacity", 1) == 1
        assert not {"play", "copy", "mark", "detailKeys"}.intersection(ui)
        for control, variable in (("movieFeedChoices", "activeFeedChoice"),
                                  ("seasonChoices", "activeSeasonChoice"),
                                  ("streams", "activeSourceUID")):
            actions = next(event["action"] for event in ui[control]["events"] if event["triggers"] == "changed")
            assert actions[-1]["async"]
            assert actions[-1]["args"] == [
                "ui", "list-selection-sound", "{var:session}",
                "{var:" + variable + "}", "{var:" + variable + "BeforeChange}",
            ]
        media_moves = {binding["shortcut"]: binding["action"] for binding in ui["categoryRow-movie"]["shortcuts"]}
        assert media_moves["↓"][-1]["args"][-2:] == ["series", "movie"]
        assert media_moves["↑"]["type"] == "json"
        assert [item["text"] for item in ui["streams"]["menu"]] == ["Play", "Download to Downloads", "Copy URL"]
        assert ui["streams"]["menu"][1]["action"][1]["async"] is True
        fields = {node.get("id"): node for node in components(ui["streams"]["cell"]["root"])}
        assert fields["streamFilename"]["font"]["size"] < fields["streamName"]["font"]["size"]
        assert fields["streamFilename"]["opacity"] < 0.7
        source_header, source_body = fields["streamLabels"]["components"]
        assert fields["streamLabels"]["padding"] == 14 and ui["streams"]["cell"]["height"] == 84
        assert source_header["id"] == "streamQuality" and source_header["constraints"]["region"] == "top"
        assert fields["streamQualityArtwork"]["resize"] == "fit"
        for name in (asset for asset in FORMAT_ASSETS if asset.endswith(".png")):
            png = (packaged / UI_PACKAGE / name).read_bytes()
            badge = Path(name).stem
            height = 234 if badge in {
                "hdr10", "hdr10-plus", "1440p", "1080p", "720p", "480p", "360p",
                "web-dl", "sdr", "web-rip", "cam", "telesync", "unknown", "hdtv", "576p", "hlg", "bd-rip", "remux",
            } else 339
            assert struct.unpack(">IIBB", png[16:26])[1:] == (height, 8, 6)
        assert fields["streamPlayIndicator"]["image"]["src"] == "source-play.svg"
        button = fields["streamDownloadButton"]
        assert button["image"]["src"] == "source-download.svg" and button["image"]["size"] == {"width": 20, "height": 20}
        action = button["events"][0]["action"]
        assert button["events"][0]["triggers"] == "actioned"
        assert action[0]["args"][1] == "download-toggle" and action[1] == ui["streams"]["menu"][1]["action"][1]
        assert button["effect"] == "glass" and button["bordershape"] == "circle"
        assert {item["triggers"] for item in ui["streams"]["events"]} == {"actioned", "changed"}
        caption, stats = source_body["components"]
        assert caption["id"] == "streamFilename" and caption["constraints"]["region"] == "top"
        assert fields["streamMetadataArtwork"]["constraints"]["size"] == {"width": 390, "height": 17}
        for icon in ("save.svg", "user.svg"):
            svg_file = packaged / UI_PACKAGE / icon
            assert 'stroke="#FFFFFF"' in svg_file.read_text()
        assert ui["streams"]["cell"]["selected"] == {
            "streamAccent.opacity": 1, "streamPlayIndicator.opacity": 1, "streamDownloadButton.hidden": False,
        }
        assert ui["streams"]["cell"]["init"]["streamAccent.opacity"] == 0
        assert ui["streams"]["cell"]["init"]["streamPlayIndicator.opacity"] == 0
        fallback_accent = {"light": "#00000024", "dark": "#FFFFFF30"}
        assert ui["streams"]["cell"]["init"]["streamAccent.background"] == fallback_accent
        assert ui["episodes"]["cell"]["selected"]["episodeCell.background"] == {
            "light": "#00000013", "dark": "#FFFFFF10",
        }
        assert ui["categoryMenu"]["background"] == ui["movieFeedMenu"]["background"] == "#35353BF2"
        assert ui["seasonMenuFrost"]["background"] == "#252525F2"
        assert ui["seasonChoices"]["cell"]["selected"] == {"seasonChoice.background": "#FFFFFF30"}
        print("PASS workflow archive, plist, signed universal executable, and configuration")
        public = Alfred(packaged, temp / "public")
        assert pick(public.filter(), "Trending Movies")
        launch = public.ui("init", "")
        assert launch["variables"]["zoom"] == "3"
        for step, expected in [("-1", "2"), ("-1", "1"), ("-1", "0"), ("reset", "3")]:
            state = launch["variables"]
            changed = public.ui("zoom-detail", state["session"], state["zoom"], step, "[]", "0", "movie", "[]")
            launch = public.ui("init", "")
            assert launch["variables"]["zoom"] == changed["variables"]["zoom"] == expected
            assert launch["window"] == changed["window"]
        print("PASS fresh maximum, saved smaller frames and persistent reset")
        if not offline:
            check_public(public)

        harness = temp / "fixture"
        shutil.copytree(packaged, harness)
        main_file = harness / "main.swift"
        main_file.write_text(TEST_MAIN)
        compile_program(harness / "popped", platform.machine(), main=main_file)
        subprocess.run([harness / "popped", "test-nuvio-torrentio"], check=True)
        print("PASS Torrentio credential routing for movies and episodes")
        event = temp / "player-action.json"
        with fixture_server() as (base, requests):
            fixture = Alfred(harness, temp / "local",
                             addon_manifest=f"{base}{ADDON}/manifest.json?ticket={MARKER}",
                             POPPED_TEST_CATALOG=base, POPPED_TEST_EVENT=str(event))
            check_fixture(fixture, event, requests)
            browser = Alfred(harness, temp / "browser",
                             addon_manifest=f"{base}{ADDON}/manifest.json?ticket={MARKER}",
                             POPPED_TEST_CATALOG=base, POPPED_TEST_EVENT=str(event))
            check_native_fixture(browser, event, requests)
            feeds = Alfred(harness, temp / "feeds", POPPED_TEST_CATALOG=base)
            check_movie_feeds(feeds, requests)
            nuvio = Alfred(harness, temp / "nuvio", nuvio_repository="sample",
                           addon_manifest=f"{base}{ADDON}/manifest.json?ticket={MARKER}",
                           POPPED_TEST_CATALOG=base, POPPED_TEST_EVENT=str(event))
            check_nuvio_support(nuvio, event, requests)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--offline", action="store_true", help="Skip public Cinemeta requests")
    parser.add_argument("--package", type=Path, default=ROOT / "Popped.alfredworkflow")
    options = parser.parse_args()
    main(options.offline, options.package)
