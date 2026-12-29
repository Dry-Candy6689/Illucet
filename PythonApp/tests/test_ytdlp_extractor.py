"""Deterministic tests for Illucet's yt-dlp metadata boundary."""

from __future__ import annotations

import json
import sys
import time
import types
import unittest
from unittest.mock import patch

native = types.ModuleType("_illucet_native")
native.is_cancelled = lambda: False
import illucet_dependency_versions as pinned_versions
native.quickjs_version = lambda: pinned_versions.QUICKJS_VERSION
native.quickjs_evaluate = (
    lambda *args: '{"type":"result","responses":[]}'
)
native.emit_json = lambda value: None
sys.modules.setdefault("_illucet_native", native)

import illucet_ytdlp_extractor as extractor
import illucet_ytdlp_provider as provider
import illucet_bridge
import illucet_watch_channel as channel_page
import illucet_watch_search as search_page


class _FakeYoutubeDL:
    last_options: dict[str, object] | None = None

    def __init__(self, options: dict[str, object]) -> None:
        type(self).last_options = options

    def __enter__(self):
        return self

    def __exit__(self, *args: object) -> None:
        del args

    def extract_info(
        self,
        url: str,
        *,
        download: bool,
    ) -> dict[str, object]:
        if url != "https://www.youtube.com/watch?v=dQw4w9WgXcQ":
            raise AssertionError(url)
        if download is not False:
            raise AssertionError("Metadata action enabled a download")
        diagnostics = provider._active_extraction_diagnostics.get()
        assert diagnostics is not None
        diagnostics.update(
            {
                "provider_constructed_count": 1,
                "provider_available_count": 1,
                "provider_available": True,
                "bulk_solve_call_count": 1,
                "challenge_provider_used": True,
                "challenge_request_count": 2,
                "challenge_response_count": 2,
                "challenge_types": {"n", "sig"},
                "challenge_request_counts": {"n": 1, "sig": 1},
                "challenge_response_counts": {"n": 1, "sig": 1},
                "runtime_call_count": 1,
                "ejs_core_sha3_512": "a" * 128,
                "ejs_library_sha3_512": "b" * 128,
            }
        )
        return {
            "id": "dQw4w9WgXcQ",
            "title": "Fixture title",
            "channel": "Fixture channel",
            "uploader": "Fixture uploader",
            "duration": 212.5,
            "upload_date": "20091025",
            "description": "safe text token=must-not-leak",
            "is_live": False,
            "live_status": "not_live",
            "thumbnails": [
                {
                    "url": (
                        "https://i.ytimg.com/vi/dQw4w9WgXcQ/"
                        "maxresdefault.jpg?sqp=secret"
                    ),
                    "width": 1_280,
                    "height": 720,
                    "id": "maxres",
                }
            ],
            "chapters": [
                {
                    "title": "Intro",
                    "start_time": 0,
                    "end_time": 10,
                }
            ],
            "subtitles": {
                "en": [
                    {
                        "url": (
                            "https://captions.example.invalid/manual/en.vtt?"
                            "lang=en&format=vtt"
                        ),
                        "ext": "vtt",
                        "name": "English",
                    }
                ]
            },
            "automatic_captions": {
                "es": [
                    {
                        "url": (
                            "https://captions.example.invalid/automatic/"
                            "es.vtt?lang=es&format=vtt"
                        ),
                        "ext": "vtt",
                        "name": "Spanish (automatic)",
                    }
                ]
            },
            "formats": [
                {
                    "format_id": "18",
                    "url": (
                        "https://signed.invalid/video?"
                        "sig=must-not-leak&n=must-not-leak"
                    ),
                    "manifest_url": (
                        "https://signed.invalid/manifest?"
                        "token=must-not-leak"
                    ),
                    "http_headers": {
                        "Authorization": "Bearer must-not-leak"
                    },
                    "cookies": "COOKIE=must-not-leak",
                    "ext": "mp4",
                    "container": "mp4",
                    "vcodec": "avc1.42001E",
                    "acodec": "mp4a.40.2",
                    "width": 640,
                    "height": 360,
                    "fps": 30,
                    "dynamic_range": "SDR",
                    "abr": 96.0,
                    "vbr": 500.0,
                    "tbr": 596.0,
                    "filesize_approx": 123_456,
                    "protocol": "https",
                },
                {
                    "format_id": "sb0",
                    "url": "https://signed.invalid/storyboard",
                    "vcodec": "none",
                    "acodec": "none",
                    "protocol": "mhtml",
                },
                {
                    "format_id": "drm",
                    "url": "https://signed.invalid/drm",
                    "vcodec": "vp9",
                    "acodec": "none",
                    "has_drm": True,
                    "protocol": "https",
                },
            ],
        }


class _FakePlaylistYoutubeDL:
    last_options: dict[str, object] | None = None
    last_url: str | None = None

    def __init__(self, options: dict[str, object]) -> None:
        type(self).last_options = options

    def __enter__(self):
        return self

    def __exit__(self, *args: object) -> None:
        del args

    def extract_info(
        self,
        url: str,
        *,
        download: bool,
    ) -> dict[str, object]:
        type(self).last_url = url
        if download is not False:
            raise AssertionError("Playlist action enabled a download")
        return {
            "_type": "playlist",
            "id": "PLFixture_123",
            "title": "Fixture playlist token=must-not-leak",
            "channel": "Fixture creator",
            "playlist_count": 4,
            "thumbnail": (
                "https://i.ytimg.com/vi/AbCdEf123_-/"
                "hqdefault.jpg?signature=must-not-leak"
            ),
            "webpage_url": (
                "https://www.youtube.com/playlist?"
                "list=PLFixture_123&token=must-not-leak"
            ),
            "entries": [
                {
                    "id": "AbCdEf123_-",
                    "title": "First",
                    "channel": "Fixture creator",
                    "duration": 12.5,
                    "playlist_index": 1,
                    "url": "https://www.youtube.com/shorts/AbCdEf123_-",
                    "thumbnail": (
                        "https://i.ytimg.com/vi/AbCdEf123_-/"
                        "hqdefault.jpg?sig=must-not-leak"
                    ),
                    "filesize_approx": 1_000,
                    "formats": [
                        {
                            "url": (
                                "https://signed.invalid/media?"
                                "token=must-not-leak"
                            )
                        }
                    ],
                },
                {
                    "id": "ZyXwVu987_-",
                    "title": "[Private video]",
                    "availability": "needs_auth",
                    "playlist_index": 2,
                    "url": "https://signed.invalid/private?sig=secret",
                },
                None,
                {
                    "id": "MnOpQr456_-",
                    "title": "Fourth",
                    "duration": 20,
                    "playlist_index": 4,
                    "url": "https://www.youtube.com/shorts/MnOpQr456_-",
                    "filesize": 3_000,
                },
            ],
        }


class _FakeStreamYoutubeDL:
    downloader_options: object = {
        "http_chunk_size": 10 * 1024 * 1024,
    }

    def __init__(self, options: dict[str, object]) -> None:
        del options

    def __enter__(self):
        return self

    def __exit__(self, *args: object) -> None:
        del args

    def extract_info(
        self,
        url: str,
        *,
        download: bool,
    ) -> dict[str, object]:
        if url != "https://www.youtube.com/watch?v=dQw4w9WgXcQ":
            raise AssertionError(url)
        if download is not False:
            raise AssertionError("Stream resolution enabled a download")
        return {
            "id": "dQw4w9WgXcQ",
            "formats": [
                {
                    "format_id": "251",
                    "url": (
                        "https://rr1---sn-fixture.googlevideo.com/"
                        "videoplayback?sig=transport-secret"
                    ),
                    "http_headers": {
                        "User-Agent": "Illucet fixture",
                        "Authorization": "Bearer header-secret",
                    },
                    "ext": "webm",
                    "vcodec": "none",
                    "acodec": "opus",
                    "filesize": 12_345,
                    "protocol": "https",
                    "downloader_options": self.downloader_options,
                }
            ],
        }


def _dash_info(
    *,
    fragments: object | None = None,
) -> dict[str, object]:
    return {
        "id": "dQw4w9WgXcQ",
        "is_live": False,
        "live_status": "not_live",
        "formats": [
            {
                "format_id": "137-dashy",
                "url": (
                    "https://rr1---sn-fixture.googlevideo.com/"
                    "videoplayback?sig=manifest-secret"
                ),
                "fragment_base_url": (
                    "https://rr1---sn-fixture.googlevideo.com/dash/"
                ),
                "fragments": fragments
                if fragments is not None
                else [
                    {
                        "url": (
                            "https://rr1---sn-fixture.googlevideo.com/"
                            "videoplayback?range=0-9&sig=first"
                        ),
                        "filesize": 10,
                    },
                    {
                        "path": "segment-2.m4s?sig=second",
                        "filesize": 20,
                    },
                    {
                        "url": (
                            "https://rr1---sn-fixture.googlevideo.com/"
                            "videoplayback?range=0-9&sig=first"
                        ),
                        "filesize": 10,
                    },
                ],
                "http_headers": {"User-Agent": "Illucet DASH fixture"},
                "ext": "mp4",
                "vcodec": "avc1.640028",
                "acodec": "none",
                "protocol": "http_dash_segments",
                "has_drm": False,
                "filesize": 40,
                "filesize_approx": 4_000,
            }
        ],
    }


class _FakeDASHYoutubeDL:
    info: dict[str, object] = _dash_info()

    def __init__(self, options: dict[str, object]) -> None:
        del options

    def __enter__(self):
        return self

    def __exit__(self, *args: object) -> None:
        del args

    def extract_info(
        self,
        url: str,
        *,
        download: bool,
    ) -> dict[str, object]:
        if url != "https://www.youtube.com/watch?v=dQw4w9WgXcQ":
            raise AssertionError(url)
        if download is not False:
            raise AssertionError("DASH resolution enabled a download")
        return self.info


def _hls_info() -> dict[str, object]:
    return {
        "id": "dQw4w9WgXcQ",
        "is_live": False,
        "live_status": "not_live",
        "formats": [
            {
                "format_id": "hls-720",
                "url": (
                    "https://manifest.googlevideo.com/api/manifest/"
                    "hls_variant/playlist/index.m3u8?sig=media-secret"
                ),
                "manifest_url": (
                    "https://manifest.googlevideo.com/api/manifest/"
                    "hls_playlist/master.m3u8?sig=master-secret"
                ),
                "http_headers": {
                    "User-Agent": "Illucet HLS fixture",
                    "Accept-Language": "en-US",
                },
                "ext": "mp4",
                "vcodec": "avc1.64001f",
                "acodec": "mp4a.40.2",
                "protocol": "m3u8_native",
                "has_drm": False,
            }
        ],
    }


class _FakeHLSYoutubeDL:
    info: dict[str, object] = _hls_info()

    def __init__(self, options: dict[str, object]) -> None:
        del options

    def __enter__(self):
        return self

    def __exit__(self, *args: object) -> None:
        del args

    def extract_info(
        self,
        url: str,
        *,
        download: bool,
    ) -> dict[str, object]:
        if url != "https://www.youtube.com/watch?v=dQw4w9WgXcQ":
            raise AssertionError(url)
        if download is not False:
            raise AssertionError("HLS resolution enabled a download")
        return self.info


class YTDLPExtractorTests(unittest.TestCase):
    def test_preference_rank_preserves_order_without_transport_secrets(self):
        raw = [
            {"format_id": "aac", "ext": "m4a", "vcodec": "none", "acodec": "mp4a.40.2", "abr": 256,
             "url": "https://example.invalid/media?token=secret", "http_headers": {"Cookie": "secret"}},
            {"format_id": "drm", "has_drm": True},
            {"format_id": "opus", "ext": "webm", "vcodec": "none", "acodec": "opus", "abr": 160,
             "url": "https://example.invalid/opus?token=secret"},
        ]
        formats = extractor._sanitize_formats(raw)
        self.assertEqual([item["format_id"] for item in formats], ["aac", "opus"])
        self.assertEqual([item["extractor_preference_rank"] for item in formats], [0, 2])
        self.assertNotIn("secret", json.dumps(formats))
        self.assertTrue(all("url" not in item and "http_headers" not in item for item in formats))

    def test_completed_replays_preserve_exact_vod_fragment_plans(self) -> None:
        for make_info, factory, resolve, format_id in (
            (_dash_info, _FakeDASHYoutubeDL, extractor.resolve_dash_fragment_plan, "137-dashy"),
            (_hls_info, _FakeHLSYoutubeDL, extractor.resolve_hls_playlist_plan, "hls-720"),
        ):
            with self.subTest(format_id=format_id):
                request = {"url": "https://youtu.be/dQw4w9WgXcQ", "format_id": format_id}
                factory.info = make_info()
                vod = resolve(request, ydl_factory=factory)
                replay = make_info()
                replay["live_status"] = "was_live"
                replay["was_live"] = True
                factory.info = replay
                self.assertEqual(resolve(request, ydl_factory=factory), vod)

    def test_replay_admission_rejects_unfinished_and_malformed_sources(self) -> None:
        for make_info, factory, resolve, format_id, code in (
            (_dash_info, _FakeDASHYoutubeDL, extractor.resolve_dash_fragment_plan,
             "137-dashy", "unsupported_live_fragment_plan"),
            (_hls_info, _FakeHLSYoutubeDL, extractor.resolve_hls_playlist_plan,
             "hls-720", "unsupported_live_hls_playlist"),
        ):
            cases = [
                {"live_status": status} for status in
                ("is_live", "is_upcoming", "post_live", "unknown", "", " " * 65,
                 [], {}, False, 1)
            ] + [
                {"live_status": "was_live", "is_live": value}
                for value in (True, 0, 1, "false", [], {})
            ]
            for updates in cases:
                with self.subTest(format_id=format_id, updates=updates):
                    info = make_info()
                    info.update(updates)
                    factory.info = info
                    with self.assertRaises(extractor.SafeExtractionFailure) as error:
                        resolve({"url": "https://youtu.be/dQw4w9WgXcQ", "format_id": format_id},
                                ydl_factory=factory)
                    self.assertEqual(error.exception.code, code)

            # A processed-replay label does not authorize a live-from-start format.
            info = make_info()
            info["live_status"] = "was_live"
            info["formats"][0]["is_from_start"] = True
            factory.info = info
            with self.assertRaises(extractor.SafeExtractionFailure) as error:
                resolve({"url": "https://youtu.be/dQw4w9WgXcQ", "format_id": format_id},
                        ydl_factory=factory)
            self.assertEqual(error.exception.code, code)

    def test_pinned_provider_contract_and_ejs_challenge_seam(self) -> None:
        provider._assert_runtime_contract()
        smoke = provider.run_initialized_provider_smoke()
        fail_closed = provider.run_fail_closed_director_smoke()

        self.assertTrue(smoke["provider_registered"])
        self.assertTrue(smoke["available"])
        self.assertEqual(smoke["provider_key"], "IllucetQuickJS")
        self.assertEqual(smoke["yt_dlp_version"], provider.EXPECTED_YTDLP_VERSION)
        self.assertEqual(smoke["ejs_version"], pinned_versions.YTDLP_EJS_VERSION)
        self.assertEqual(
            smoke["core_hash"],
            "cd871f794977551e678f0a4ab4be2200210ebdc6a577778c66ffc93b890ed95a"
            "ce74f4c861d308e8624fd53330bb658ef2a593b2c84a636bab2bfa945ceb9ac2",
        )
        self.assertEqual(
            smoke["library_hash"],
            "598d95a352b2dbdd2717ae55345ecb3518a1477dcec6793146871981c499bafe"
            "2febc192374db02084c9be17b6f79be63d77ce5bf891ea05a621b7f4c8a7fbbb",
        )
        self.assertEqual(
            json.loads(str(smoke["output"])),
            {"type": "result", "responses": []},
        )
        self.assertTrue(fail_closed["all_cases_passed"])
        self.assertFalse(fail_closed["sensitive_log_found"])

    def test_metadata_action_is_strict_and_secret_free(self) -> None:
        result = extractor.extract_metadata(
            {
                "action": "extract_metadata",
                "url": (
                    " https://youtu.be/dQw4w9WgXcQ?"
                    "si=tracking-value "
                ),
                "download": False,
            },
            ydl_factory=_FakeYoutubeDL,
        )

        metadata = result["metadata"]
        self.assertEqual(
            metadata["canonical_url"],
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
        )
        self.assertEqual(metadata["upload_date"], "2009-10-25")
        self.assertEqual(metadata["duration_seconds"], 212.5)
        self.assertEqual(len(metadata["formats"]), 1)
        self.assertEqual(metadata["formats"][0]["format_id"], "18")
        self.assertEqual(
            metadata["formats"][0]["source_type"],
            "direct_http",
        )
        self.assertEqual(len(metadata["subtitles"]), 2)
        manual, automatic = metadata["subtitles"]
        self.assertEqual(manual["language"], "en")
        self.assertEqual(manual["name"], "English")
        self.assertIs(manual["automatic"], False)
        self.assertRegex(manual["track_id"], r"^subtitle-[0-9a-f]{24}$")
        self.assertEqual(
            manual["formats"][0]["url"],
            (
                "https://captions.example.invalid/manual/en.vtt?"
                "lang=en&format=vtt"
            ),
        )
        self.assertEqual(manual["formats"][0]["extension"], "vtt")
        self.assertRegex(
            manual["formats"][0]["format_id"],
            r"^subtitle-format-[0-9a-f]{24}$",
        )
        self.assertEqual(automatic["language"], "es")
        self.assertEqual(automatic["name"], "Spanish (automatic)")
        self.assertIs(automatic["automatic"], True)
        self.assertNotEqual(manual["track_id"], automatic["track_id"])
        self.assertEqual(
            metadata["thumbnails"][0]["url"],
            (
                "https://i.ytimg.com/vi/dQw4w9WgXcQ/"
                "maxresdefault.jpg"
            ),
        )

        encoded = json.dumps(result, sort_keys=True)
        self.assertNotIn("signed.invalid", encoded)
        self.assertNotIn("must-not-leak", encoded)
        self.assertNotIn("tracking-value", encoded)
        self.assertNotIn("Authorization", encoded)
        self.assertNotIn("COOKIE=", encoded)
        media_format = metadata["formats"][0]
        for excluded_key in (
            "url",
            "manifest_url",
            "fragments",
            "http_headers",
            "cookies",
        ):
            self.assertNotIn(excluded_key, media_format)

        evidence = result["provider_evidence"]
        self.assertEqual(evidence["format_count"], 1)
        self.assertEqual(evidence["challenge_request_count"], 2)
        self.assertEqual(evidence["challenge_response_count"], 2)
        self.assertEqual(
            evidence["challenge_request_counts"],
            {"n": 1, "sig": 1},
        )
        self.assertEqual(evidence["runtime_call_count"], 1)
        self.assertEqual(evidence["runtime_error_count"], 0)
        self.assertRegex(
            evidence["format_inventory_sha256"],
            r"^[0-9a-f]{64}$",
        )

    def test_subtitle_urls_fail_closed_and_identities_are_deterministic(
        self,
    ) -> None:
        valid_one = "https://captions.example.invalid/en/one.vtt"
        valid_two = "https://captions.example.invalid/en/two.vtt"
        invalid_urls = (
            None,
            "",
            "http://captions.example.invalid/en.vtt",
            "file:///private/tmp/en.vtt",
            "data:text/vtt,fixture",
            "javascript:alert(1)",
            "https://user:password@captions.example.invalid/en.vtt",
            " https://captions.example.invalid/en.vtt",
            "https://captions.example.invalid\\@elsewhere.invalid/en.vtt",
            "https://captions.example.invalid:99999/en.vtt",
            "https:///missing-host.vtt",
            "https://captions.example.invalid/" + ("x" * 4_096),
        )
        raw_formats = [
            {"url": valid_one, "ext": "vtt", "name": "English"},
            {"url": valid_one, "ext": "vtt", "name": "duplicate"},
            {"url": valid_two, "ext": "vtt", "name": "English"},
            *(
                {"url": url, "ext": "vtt", "name": "invalid"}
                for url in invalid_urls
            ),
        ]
        source = {"en": raw_formats}

        first = extractor._subtitle_records(source, automatic=False)
        second = extractor._subtitle_records(source, automatic=False)
        automatic = extractor._subtitle_records(source, automatic=True)

        self.assertEqual(first, second)
        self.assertEqual(len(first), 1)
        self.assertEqual(len(first[0]["formats"]), 2)
        self.assertEqual(
            [item["url"] for item in first[0]["formats"]],
            [valid_one, valid_two],
        )
        format_ids = [
            item["format_id"] for item in first[0]["formats"]
        ]
        self.assertEqual(len(set(format_ids)), 2)
        self.assertNotIn("captions", first[0]["track_id"])
        self.assertNotIn("captions", "".join(format_ids))
        self.assertNotEqual(first[0]["track_id"], automatic[0]["track_id"])

    def test_subtitle_record_bounds_drop_bad_text_and_reject_huge_lists(
        self,
    ) -> None:
        self.assertEqual(
            extractor._subtitle_records(
                {"x" * 129: [{"url": "https://captions.invalid/x.vtt"}]},
                automatic=False,
            ),
            [],
        )
        records = extractor._subtitle_records(
            {
                "en": [
                    {
                        "url": "https://captions.invalid/en.vtt",
                        "ext": "x" * 33,
                        "name": "x" * 257,
                    }
                ]
            },
            automatic=False,
        )
        self.assertEqual(records, [])
        usable = extractor._subtitle_records({"en": [{
            "url": "https://captions.invalid/en.vtt", "ext": "vtt", "name": "x" * 257,
        }]}, automatic=False)
        self.assertIsNone(usable[0]["formats"][0]["name"])

        with self.assertRaises(
            extractor.SafeExtractionFailure
        ) as languages:
            extractor._subtitle_records(
                {
                    f"language-{index}": []
                    for index in range(extractor._MAX_SUBTITLE_LANGUAGES + 1)
                },
                automatic=False,
            )
        self.assertEqual(languages.exception.code, "metadata_too_large")

        with self.assertRaises(extractor.SafeExtractionFailure) as formats:
            extractor._subtitle_records(
                {
                    "en": [
                        {"url": "https://captions.invalid/en.vtt"}
                    ]
                    * (extractor._MAX_SUBTITLE_FORMATS + 1)
                },
                automatic=False,
            )
        self.assertEqual(formats.exception.code, "metadata_too_large")

    def test_crowded_subtitle_catalog_keeps_every_selectable_identity(self) -> None:
        languages, versions = 177, 19
        source = {
            f"lang-{language}": [
                {"url": f"https://captions.invalid/{language}/{version}/{ext}?padding=" + "x" * 400,
                 "ext": ext, "name": f"Translation {version}"}
                for version in range(versions)
                for ext in ["json3", "srv1", "srv2", "srv3", "ttml", "srt", "vtt"]
            ] for language in range(languages)
        }
        self.assertGreater(len(json.dumps(source).encode()), extractor._MAX_OUTPUT_BYTES)
        records = extractor._subtitle_records(source, automatic=True)
        self.assertEqual(len(records), languages)
        self.assertEqual(sum(len(track["formats"]) for track in records), languages * versions)
        self.assertLess(len(json.dumps(records).encode()), extractor._MAX_OUTPUT_BYTES)
        for track in records:
            expected_track = extractor._subtitle_identity("subtitle", "automatic", track["language"])
            self.assertEqual(track["track_id"], expected_track)
            for version, item in enumerate(track["formats"]):
                self.assertEqual(item["extension"], "vtt")
                self.assertEqual(item["format_id"], extractor._subtitle_identity(
                    "subtitle-format", expected_track, "vtt", f"Translation {version}", 0))

    def test_subtitle_filter_keeps_case_insensitive_vtt_and_manual_identities(self) -> None:
        source = {"en": [
            {"url": "https://captions.invalid/a.json", "ext": "json3", "name": "English"},
            {"url": "https://captions.invalid/a.vtt", "ext": "VTT", "name": "English"},
            {"url": "https://captions.invalid/b.vtt", "ext": "vtt", "name": "English"},
            {"url": "https://captions.invalid/b.vtt", "ext": "vtt", "name": "English"},
        ]}
        records = extractor._subtitle_records(source, automatic=False)
        self.assertEqual(len(records[0]["formats"]), 2)
        self.assertFalse(records[0]["automatic"])
        self.assertEqual(records, extractor._subtitle_records(source, automatic=False))

    def test_text_bounds_measure_utf8_bytes(self) -> None:
        self.assertEqual(extractor._bounded_text("é" * 256, maximum=512), "é" * 256)
        with self.assertRaises(extractor.SafeExtractionFailure):
            extractor._bounded_text("é" * 257, maximum=512)
        self.assertIsNone(extractor._safe_subtitle_text("é" * 129, maximum=256))

    def test_metadata_limit_includes_outer_envelope(self) -> None:
        from unittest.mock import patch
        data = {"metadata": {"title": "x" * 180}, "provider_evidence": {}}
        limit = len(json.dumps(data["metadata"], separators=(",", ":")).encode()) + 1
        with patch.object(extractor, "extract_metadata", return_value=data), patch.object(extractor, "_MAX_OUTPUT_BYTES", limit):
            response = json.loads(illucet_bridge._extract_metadata({"url": "https://youtu.be/dQw4w9WgXcQ"}))
        self.assertFalse(response["ok"])
        self.assertEqual(response["error"]["code"], "metadata_too_large")

    def test_metadata_options_disable_unsafe_paths(self) -> None:
        extractor.extract_metadata(
            {
                "url": "https://youtu.be/dQw4w9WgXcQ",
                "download": False,
            },
            ydl_factory=_FakeYoutubeDL,
        )
        options = _FakeYoutubeDL.last_options
        assert options is not None
        self.assertIs(options["skip_download"], True)
        self.assertIs(options["noplaylist"], True)
        self.assertIs(options["extract_flat"], False)
        self.assertIs(options["ignore_no_formats_error"], False)
        self.assertIs(options["allow_unplayable_formats"], False)
        self.assertIs(options["check_formats"], False)
        self.assertEqual(options["age_limit"], 0)
        self.assertEqual(options["allowed_extractors"], ["youtube"])
        self.assertEqual(options["js_runtimes"], {})
        self.assertEqual(options["remote_components"], set())
        self.assertEqual(options["proxy"], "")
        self.assertIs(options["prefer_insecure"], False)
        self.assertIs(options["debug_printtraffic"], False)
        self.assertIs(options["cachedir"], False)
        self.assertIs(options["enable_file_urls"], False)
        self.assertIs(options["geo_bypass"], False)
        self.assertIs(options["nocheckcertificate"], False)
        self.assertEqual(options["socket_timeout"], 15)

    def test_valid_http_chunk_size_projects_through_typed_stream(self) -> None:
        _FakeStreamYoutubeDL.downloader_options = {
            "http_chunk_size": 10 * 1024 * 1024,
            "arbitrary_option": "must-not-cross-bridge",
            "cookies": "COOKIE=downloader-secret",
        }

        result = extractor.resolve_streams(
            {
                "url": "https://youtu.be/dQw4w9WgXcQ",
                "format_ids": ["251"],
            },
            ydl_factory=_FakeStreamYoutubeDL,
        )

        self.assertEqual(result["video_id"], "dQw4w9WgXcQ")
        self.assertEqual(len(result["streams"]), 1)
        stream = result["streams"][0]
        self.assertEqual(stream["format_id"], "251")
        self.assertEqual(stream["http_chunk_size"], 10 * 1024 * 1024)
        self.assertEqual(stream["http_headers"], {
            "User-Agent": "Illucet fixture",
        })
        encoded = json.dumps(result, sort_keys=True)
        self.assertNotIn("downloader_options", encoded)
        self.assertNotIn("arbitrary_option", encoded)
        self.assertNotIn("must-not-cross-bridge", encoded)
        self.assertNotIn("downloader-secret", encoded)
        self.assertNotIn("header-secret", encoded)

    def test_missing_http_chunk_size_remains_absent(self) -> None:
        _FakeStreamYoutubeDL.downloader_options = {
            "arbitrary_option": 1,
        }

        result = extractor.resolve_streams(
            {
                "url": "https://youtu.be/dQw4w9WgXcQ",
                "format_ids": ["251"],
            },
            ydl_factory=_FakeStreamYoutubeDL,
        )

        self.assertNotIn("http_chunk_size", result["streams"][0])

    def test_stream_availability_is_absolute_and_bounded(self) -> None:
        from unittest.mock import patch
        now = 1_800_000_000
        base = _FakeStreamYoutubeDL({}).extract_info(
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ", download=False)
        for value in (0, now - 1, now + 4, now + 4.25, None):
            with self.subTest(value=value):
                info = json.loads(json.dumps(base))
                info["formats"][0]["available_at"] = value
                with patch.object(extractor.time, "time", return_value=now), \
                     patch.object(_FakeStreamYoutubeDL, "extract_info", return_value=info):
                    result = extractor.resolve_streams(
                        {"url": "https://youtu.be/dQw4w9WgXcQ", "format_ids": ["251"]},
                        ydl_factory=_FakeStreamYoutubeDL)
                self.assertEqual(result["streams"][0].get("available_at"), value)
        for value in (True, "1800000004", -1, now + 601, float("nan"),
                      float("inf"), 10 ** 1000, {}, []):
            with self.subTest(invalid_type=type(value).__name__):
                info = json.loads(json.dumps(base))
                info["formats"][0]["available_at"] = value
                with patch.object(extractor.time, "time", return_value=now), \
                     patch.object(_FakeStreamYoutubeDL, "extract_info", return_value=info):
                    with self.assertRaises(extractor.SafeExtractionFailure) as caught:
                        extractor.resolve_streams(
                            {"url": "https://youtu.be/dQw4w9WgXcQ", "format_ids": ["251"]},
                            ydl_factory=_FakeStreamYoutubeDL)
                self.assertEqual(caught.exception.code, "invalid_stream_availability")

    def test_fragment_and_playlist_plans_keep_the_availability_deadline(self) -> None:
        from unittest.mock import patch
        deadline = 1_800_000_004
        for factory, info, action, format_id in (
            (_FakeDASHYoutubeDL, _dash_info(), extractor.resolve_dash_fragment_plan, "137-dashy"),
            (_FakeHLSYoutubeDL, _hls_info(), extractor.resolve_hls_playlist_plan, "hls-720"),
        ):
            with self.subTest(format_id=format_id):
                info["formats"][0]["available_at"] = deadline
                with patch.object(extractor.time, "time", return_value=deadline - 4), \
                     patch.object(factory, "info", info):
                    result = action({"url": "https://youtu.be/dQw4w9WgXcQ", "format_id": format_id},
                                    ydl_factory=factory)
                self.assertEqual(result["available_at"], deadline)

    def test_invalid_http_chunk_sizes_are_dropped(self) -> None:
        invalid_values = (
            -1,
            0,
            extractor._MAX_HTTP_CHUNK_SIZE_BYTES + 1,
            True,
            10.0,
            "10485760",
            [],
            {},
            None,
        )
        for value in invalid_values:
            with self.subTest(value=value):
                _FakeStreamYoutubeDL.downloader_options = {
                    "http_chunk_size": value,
                }
                result = extractor.resolve_streams(
                    {
                        "url": "https://youtu.be/dQw4w9WgXcQ",
                        "format_ids": ["251"],
                    },
                    ydl_factory=_FakeStreamYoutubeDL,
                )
                self.assertNotIn(
                    "http_chunk_size",
                    result["streams"][0],
                )

    def test_dash_fragment_plan_preserves_exact_order_and_repeats(self) -> None:
        _FakeDASHYoutubeDL.info = _dash_info()

        result = extractor.resolve_dash_fragment_plan(
            {
                "url": "https://youtu.be/dQw4w9WgXcQ",
                "format_id": "137-dashy",
                "download": False,
            },
            ydl_factory=_FakeDASHYoutubeDL,
        )

        self.assertEqual(result["video_id"], "dQw4w9WgXcQ")
        self.assertEqual(result["format_id"], "137-dashy")
        self.assertEqual(result["protocol"], "http_dash_segments")
        self.assertEqual(result["source_type"], "dash")
        self.assertEqual(result["extension"], "mp4")
        self.assertEqual(result["expected_bytes"], 40)
        self.assertEqual(result["fragment_count"], 3)
        self.assertEqual(
            [fragment["position"] for fragment in result["fragments"]],
            [0, 1, 2],
        )
        URLs = [fragment["url"] for fragment in result["fragments"]]
        self.assertEqual(
            [fragment["expected_bytes"] for fragment in result["fragments"]],
            [10, 20, 10],
        )
        self.assertEqual(URLs[0], URLs[2])
        self.assertEqual(
            URLs[1],
            (
                "https://rr1---sn-fixture.googlevideo.com/dash/"
                "segment-2.m4s?sig=second"
            ),
        )
        self.assertEqual(
            result["http_headers"],
            {"User-Agent": "Illucet DASH fixture"},
        )

    def test_dash_integrity_metadata_ignores_approximate_and_undocumented_hashes(
        self,
    ) -> None:
        info = _dash_info()
        raw_format = info["formats"][0]
        assert isinstance(raw_format, dict)
        raw_format.pop("filesize")
        fragments = raw_format["fragments"]
        assert isinstance(fragments, list)
        first = fragments[0]
        assert isinstance(first, dict)
        first["sha256"] = "not-a-documented-yt-dlp-fragment-field"
        first.pop("filesize")
        _FakeDASHYoutubeDL.info = info

        result = extractor.resolve_dash_fragment_plan(
            {
                "url": "https://youtu.be/dQw4w9WgXcQ",
                "format_id": "137-dashy",
            },
            ydl_factory=_FakeDASHYoutubeDL,
        )

        self.assertIsNone(result["expected_bytes"])
        self.assertIsNone(result["fragments"][0]["expected_bytes"])
        self.assertEqual(
            set(result["fragments"][0]),
            {"position", "url", "expected_bytes"},
        )

    def test_dash_fragment_plan_fails_closed_for_unsafe_or_ambiguous_inputs(
        self,
    ) -> None:
        safe_url = (
            "https://rr1---sn-fixture.googlevideo.com/"
            "videoplayback?range=0-9"
        )
        cases: tuple[
            tuple[str, dict[str, object], str],
            ...,
        ] = (
            (
                "orderless",
                {"fragments": {"first": {"url": safe_url}}},
                "fragment_order_unavailable",
            ),
            (
                "empty",
                {"fragments": []},
                "empty_fragment_plan",
            ),
            (
                "unsafe scheme",
                {"fragments": [{"url": "http://example.com/fragment"}]},
                "unsupported_stream_host",
            ),
            (
                "unsafe host",
                {"fragments": [{"url": "https://example.com/fragment"}]},
                "unsupported_stream_host",
            ),
            (
                "two transport identities",
                {
                    "fragments": [
                        {"url": safe_url, "path": "fragment.m4s"}
                    ]
                },
                "ambiguous_fragment_transport",
            ),
            (
                "absolute fragment path",
                {"fragments": [{"path": "/fragment.m4s"}]},
                "ambiguous_fragment_transport",
            ),
            (
                "contradictory index",
                {"fragments": [{"url": safe_url, "index": 9}]},
                "ambiguous_fragment_order",
            ),
            (
                "secret header",
                {
                    "http_headers": {
                        "Authorization": "Bearer must-not-cross"
                    }
                },
                "invalid_fragment_headers",
            ),
            (
                "case-duplicate headers",
                {
                    "http_headers": {
                        "User-Agent": "first",
                        "user-agent": "second",
                    }
                },
                "invalid_fragment_headers",
            ),
            (
                "direct protocol",
                {"protocol": "https"},
                "unsupported_stream_protocol",
            ),
            (
                "unsupported fragment transport parameters",
                {"extra_param_to_segment_url": ["token=secret"]},
                "unsupported_fragment_transport",
            ),
            (
                "DRM",
                {"has_drm": True},
                "drm_format_unsupported",
            ),
            (
                "untyped DRM state",
                {"has_drm": "unknown"},
                "drm_format_unsupported",
            ),
            (
                "invalid exact format bytes",
                {"filesize": 40.5},
                "invalid_fragment_integrity_metadata",
            ),
            (
                "unsupported container",
                {"ext": "bin"},
                "unsupported_dash_container",
            ),
            (
                "invalid exact fragment bytes",
                {
                    "fragments": [
                        {"url": safe_url, "filesize": -1}
                    ]
                },
                "invalid_fragment_integrity_metadata",
            ),
        )

        for label, updates, expected_code in cases:
            with self.subTest(label=label):
                info = _dash_info()
                raw_format = info["formats"][0]
                assert isinstance(raw_format, dict)
                raw_format.update(updates)
                _FakeDASHYoutubeDL.info = info
                with self.assertRaises(extractor.SafeExtractionFailure) as error:
                    extractor.resolve_dash_fragment_plan(
                        {
                            "url": "https://youtu.be/dQw4w9WgXcQ",
                            "format_id": "137-dashy",
                        },
                        ydl_factory=_FakeDASHYoutubeDL,
                    )
                self.assertEqual(error.exception.code, expected_code)
                self.assertNotIn("must-not-cross", error.exception.message)

        missing_extension = _dash_info()
        missing_raw_format = missing_extension["formats"][0]
        assert isinstance(missing_raw_format, dict)
        missing_raw_format.pop("ext")
        _FakeDASHYoutubeDL.info = missing_extension
        with self.assertRaises(extractor.SafeExtractionFailure) as error:
            extractor.resolve_dash_fragment_plan(
                {
                    "url": "https://youtu.be/dQw4w9WgXcQ",
                    "format_id": "137-dashy",
                },
                ydl_factory=_FakeDASHYoutubeDL,
            )
        self.assertEqual(error.exception.code, "unsupported_dash_container")

    def test_dash_fragment_plan_rejects_live_duplicate_and_unbounded_plans(
        self,
    ) -> None:
        live = _dash_info()
        live["live_status"] = "is_live"
        _FakeDASHYoutubeDL.info = live
        with self.assertRaises(extractor.SafeExtractionFailure) as error:
            extractor.resolve_dash_fragment_plan(
                {
                    "url": "https://youtu.be/dQw4w9WgXcQ",
                    "format_id": "137-dashy",
                },
                ydl_factory=_FakeDASHYoutubeDL,
            )
        self.assertEqual(
            error.exception.code,
            "unsupported_live_fragment_plan",
        )

        mismatched = _dash_info()
        mismatched["id"] = "AbCdEf123_-"
        _FakeDASHYoutubeDL.info = mismatched
        with self.assertRaises(extractor.SafeExtractionFailure) as error:
            extractor.resolve_dash_fragment_plan(
                {
                    "url": "https://youtu.be/dQw4w9WgXcQ",
                    "format_id": "137-dashy",
                },
                ydl_factory=_FakeDASHYoutubeDL,
            )
        self.assertEqual(error.exception.code, "verification_mismatch")

        duplicate = _dash_info()
        duplicate_formats = duplicate["formats"]
        assert isinstance(duplicate_formats, list)
        duplicate_formats.append(dict(duplicate_formats[0]))
        _FakeDASHYoutubeDL.info = duplicate
        with self.assertRaises(extractor.SafeExtractionFailure) as error:
            extractor.resolve_dash_fragment_plan(
                {
                    "url": "https://youtu.be/dQw4w9WgXcQ",
                    "format_id": "137-dashy",
                },
                ydl_factory=_FakeDASHYoutubeDL,
            )
        self.assertEqual(error.exception.code, "ambiguous_format_selection")

        safe_fragment = {
            "url": (
                "https://rr1---sn-fixture.googlevideo.com/fragment"
            )
        }
        _FakeDASHYoutubeDL.info = _dash_info(
            fragments=[
                dict(safe_fragment)
                for _ in range(extractor._MAX_DASH_FRAGMENTS + 1)
            ]
        )
        with self.assertRaises(extractor.SafeExtractionFailure) as error:
            extractor.resolve_dash_fragment_plan(
                {
                    "url": "https://youtu.be/dQw4w9WgXcQ",
                    "format_id": "137-dashy",
                },
                ydl_factory=_FakeDASHYoutubeDL,
            )
        self.assertEqual(error.exception.code, "fragment_plan_too_large")

        for container in (None, [], "http_chunk_size=10485760"):
            with self.subTest(container=container):
                _FakeStreamYoutubeDL.downloader_options = container
                result = extractor.resolve_streams(
                    {
                        "url": "https://youtu.be/dQw4w9WgXcQ",
                        "format_ids": ["251"],
                    },
                    ydl_factory=_FakeStreamYoutubeDL,
                )
                self.assertNotIn(
                    "http_chunk_size",
                    result["streams"][0],
                )

    def test_real_upstream_default_headers_cross_fragment_boundaries(self) -> None:
        from yt_dlp.utils.networking import std_headers
        for project in (extractor._resolved_hls_headers, extractor._resolved_fragment_headers):
            with self.subTest(project=project.__name__):
                projected = project(std_headers)
                self.assertEqual(projected["Sec-Fetch-Mode"], "navigate")
                self.assertEqual(set(projected), set(std_headers))
                for unsafe in ({"Sec-Fetch-Mode": "secret"},
                               {"Sec-Fetch-Mode": "navigate\r\nCookie: secret"},
                               {"Sec-Fetch-Mode": "navigate", "Cookie": "secret"}):
                    with self.assertRaises(extractor.SafeExtractionFailure):
                        project(unsafe)

    def test_hls_playlist_plan_preserves_exact_pinned_identity(self) -> None:
        _FakeHLSYoutubeDL.info = _hls_info()

        result = extractor.resolve_hls_playlist_plan(
            {
                "url": "https://youtu.be/dQw4w9WgXcQ",
                "format_id": "hls-720",
                "download": False,
            },
            ydl_factory=_FakeHLSYoutubeDL,
        )

        self.assertEqual(result["video_id"], "dQw4w9WgXcQ")
        self.assertEqual(result["format_id"], "hls-720")
        self.assertEqual(result["protocol"], "m3u8_native")
        self.assertEqual(result["source_type"], "hls")
        self.assertEqual(result["extension"], "mp4")
        self.assertIs(result["has_video"], True)
        self.assertIs(result["has_audio"], True)
        self.assertEqual(
            result["http_headers"],
            {
                "User-Agent": "Illucet HLS fixture",
                "Accept-Language": "en-US",
            },
        )
        self.assertIn("hls_playlist", result["manifest_url"])
        self.assertIn("hls_variant", result["media_playlist_url"])
        self.assertEqual(
            set(result),
            {
                "video_id",
                "format_id",
                "protocol",
                "source_type",
                "extension",
                "has_video",
                "has_audio",
                "http_headers",
                "manifest_url",
                "media_playlist_url",
            },
        )

        direct_media = _hls_info()
        raw_format = direct_media["formats"][0]
        assert isinstance(raw_format, dict)
        raw_format.pop("manifest_url")
        _FakeHLSYoutubeDL.info = direct_media
        direct_result = extractor.resolve_hls_playlist_plan(
            {
                "url": "https://youtu.be/dQw4w9WgXcQ",
                "format_id": "hls-720",
            },
            ydl_factory=_FakeHLSYoutubeDL,
        )
        self.assertEqual(
            direct_result["manifest_url"],
            direct_result["media_playlist_url"],
        )

    def test_hls_playlist_plan_fails_closed_for_unsupported_identity(self) -> None:
        cases: tuple[tuple[str, dict[str, object], str], ...] = (
            ("DRM", {"has_drm": "maybe"}, "drm_format_unsupported"),
            ("missing extension", {"ext": None}, "unsupported_hls_container"),
            ("unsupported extension", {"ext": "ts"}, "unsupported_hls_container"),
            ("direct protocol", {"protocol": "https"}, "unsupported_stream_protocol"),
            (
                "secret header",
                {"http_headers": {"Authorization": "Bearer must-not-cross"}},
                "invalid_hls_headers",
            ),
            (
                "case duplicate headers",
                {"http_headers": {"User-Agent": "one", "user-agent": "two"}},
                "invalid_hls_headers",
            ),
            (
                "unsafe media host",
                {"url": "https://example.invalid/media.m3u8?sig=secret"},
                "unsupported_stream_host",
            ),
            (
                "unsafe master port",
                {
                    "manifest_url": (
                        "https://manifest.googlevideo.com:8443/master.m3u8"
                    )
                },
                "unsupported_stream_host",
            ),
            (
                "credentials",
                {
                    "manifest_url": (
                        "https://user:password@manifest.googlevideo.com/"
                        "master.m3u8"
                    )
                },
                "unsupported_stream_host",
            ),
            ("AES", {"hls_aes": {}}, "unsupported_hls_transport"),
            (
                "segment query mutation",
                {"extra_param_to_segment_url": "token=secret"},
                "unsupported_hls_transport",
            ),
            ("cookies", {"cookies": "session=secret"}, "unsupported_hls_transport"),
        )

        for label, updates, expected_code in cases:
            with self.subTest(label=label):
                info = _hls_info()
                raw_format = info["formats"][0]
                assert isinstance(raw_format, dict)
                raw_format.update(updates)
                _FakeHLSYoutubeDL.info = info
                with self.assertRaises(extractor.SafeExtractionFailure) as error:
                    extractor.resolve_hls_playlist_plan(
                        {
                            "url": "https://youtu.be/dQw4w9WgXcQ",
                            "format_id": "hls-720",
                        },
                        ydl_factory=_FakeHLSYoutubeDL,
                    )
                self.assertEqual(error.exception.code, expected_code)
                self.assertNotIn("must-not-cross", error.exception.message)
                self.assertNotIn("session=secret", error.exception.message)

        duplicate = _hls_info()
        formats = duplicate["formats"]
        assert isinstance(formats, list)
        formats.append(dict(formats[0]))
        _FakeHLSYoutubeDL.info = duplicate
        with self.assertRaises(extractor.SafeExtractionFailure) as error:
            extractor.resolve_hls_playlist_plan(
                {
                    "url": "https://youtu.be/dQw4w9WgXcQ",
                    "format_id": "hls-720",
                },
                ydl_factory=_FakeHLSYoutubeDL,
            )
        self.assertEqual(error.exception.code, "ambiguous_format_selection")

        live = _hls_info()
        live["live_status"] = "is_live"
        _FakeHLSYoutubeDL.info = live
        with self.assertRaises(extractor.SafeExtractionFailure) as error:
            extractor.resolve_hls_playlist_plan(
                {
                    "url": "https://youtu.be/dQw4w9WgXcQ",
                    "format_id": "hls-720",
                },
                ydl_factory=_FakeHLSYoutubeDL,
            )
        self.assertEqual(error.exception.code, "unsupported_live_hls_playlist")

    def test_hls_bridge_action_returns_only_a_bounded_typed_error(self) -> None:
        response = json.loads(
            illucet_bridge.handle_request(
                json.dumps(
                    {
                        "action": "resolve_hls_playlist_plan",
                        "url": "https://example.com/not-media",
                        "format_id": "hls-720",
                        "download": False,
                    }
                )
            )
        )
        self.assertIs(response["ok"], False)
        self.assertEqual(response["action"], "resolve_hls_playlist_plan")
        self.assertEqual(response["error"]["code"], "unsupported_site")
        self.assertNotIn("traceback", json.dumps(response).lower())

    def test_search_filters_are_bounded_and_keep_the_query_separate(self):
        from base64 import b64decode
        filters = {"type": "shorts", "priority": "popularity", "date": "week", "duration": "short",
                   "features": ["4k", "cc", "hdr"]}
        self.assertEqual(b64decode(search_page._params(filters)).hex(), "0803120d08031009180428017001c80101")
        self.assertEqual(search_page._params({}), "")
        for invalid in ({"sp": "input"}, {"priority": 4}, {"type": "any"}, {"date": "yesterday"},
                        {"features": ["4k", "4k"]}, {"features": ["key"]}):
            with self.assertRaises(extractor.SafeExtractionFailure):
                search_page.results({"query": "test", "filters": invalid}, ydl_factory=_FakePlaylistYoutubeDL)
        rows = search_page.results({"query": "some tech & more", "filters": filters}, ydl_factory=_FakePlaylistYoutubeDL)
        self.assertIn("search_query=some+tech+%26+more&sp=", _FakePlaylistYoutubeDL.last_url)
        self.assertNotIn("must-not-leak", json.dumps(rows))
        self.assertNotIn("cookiefile", _FakePlaylistYoutubeDL.last_options)
        self.assertTrue(all(v["isShort"] for v in rows["videos"]))

    def test_search_owners_and_playlists_require_exact_public_identities(self):
        key = "UC" + "A" * 22
        row = {"id": key, "channel_id": key, "ie_key": "YoutubeTab", "title": "Channel",
               "thumbnails": [{"url": "//yt3.ggpht.com/picture_id=s88-c-k-c0x00ffffff-no-rj-mo"}]}
        self.assertEqual(channel_page._creator(row)["avatarID"], "picture_id")
        self.assertIsNone(channel_page._creator(dict(row, channel_id="UC" + "B" * 22)))

        class Mismatch(_FakePlaylistYoutubeDL):
            def extract_info(self, url, download=False):
                return {"_type": "playlist", "id": "PLaaaaaaaa", "entries": []}
        with self.assertRaises(extractor.SafeExtractionFailure):
            search_page.playlist({"playlist": "PLbbbbbbbb"}, ydl_factory=Mismatch)
        with self.assertRaises(extractor.SafeExtractionFailure):
            search_page.playlist({"playlist": "https://example.org"}, ydl_factory=Mismatch)

    def test_home_topics_use_an_isolated_public_reader(self) -> None:
        query = {"action": "watch_search", "query": "nature", "page": 0}
        with patch.object(extractor.YoutubeDL, "extract_info", return_value={"entries": []}) as read:
            for extra in ({}, {"shorts": True}):
                result = json.loads(illucet_bridge.handle_public_watch_request(json.dumps(query | extra)))
                self.assertTrue(result.get("ok"), result.get("error"))
                self.assertEqual(result.get("data"), [])
            self.assertEqual(read.call_count, 2)
            for extra in ({"cookiefile": "private"}, {"engine_preferences": {}}, {"headers": {}},
                          {"query": "https://example.invalid"}, {"page": 9}):
                bad = json.loads(illucet_bridge.handle_public_watch_request(json.dumps(query | extra)))
                self.assertFalse(bad.get("ok"))
            self.assertEqual(read.call_count, 2)

    def test_watch_search_returns_guest_metadata_without_transport_or_private_rows(self) -> None:
        rows = extractor.watch_search(
            {"action": "watch_search", "query": " short films ", "page": 1},
            ydl_factory=_FakePlaylistYoutubeDL,
        )
        self.assertEqual(_FakePlaylistYoutubeDL.last_url, "ytsearch40:short films")
        options = _FakePlaylistYoutubeDL.last_options
        self.assertEqual((options["playliststart"], options["playlistend"]), (21, 40))
        self.assertEqual(options["allowed_extractors"], ["youtube:search", "youtube"])
        self.assertTrue(all(options[key] for key in ("skip_download", "simulate", "extract_flat")))
        self.assertNotIn("cookiefile", options)
        self.assertEqual([row["id"] for row in rows], ["AbCdEf123_-", "MnOpQr456_-"])
        self.assertEqual(rows[0], {"id": "AbCdEf123_-", "title": "First", "creator": "Fixture creator",
                                   "duration": 12.5, "isShort": True})
        self.assertTrue(rows[1]["isShort"])
        self.assertNotIn("must-not-leak", json.dumps(rows))
        self.assertNotIn("signed.invalid", json.dumps(rows))

    def test_watch_history_labels_use_only_recognized_media(self) -> None:
        sample = dict(id="AbCdEf123_-", title="The session")
        self.assertNotIn("genre", extractor._watch_video(sample))
        self.assertNotIn("genre", extractor._watch_video(sample | {"categories": "Music video"}))
        for data in ({"categories": ["Music"]}, {"track": "Do not store an arbitrary title"}):
            self.assertEqual(extractor._watch_video(sample | data)["genre"], "music")
        for data in ({"media_type": "podcast"}, {"title": "A LIVE PODCAST #3"}):
            self.assertEqual(extractor._watch_video(sample | data)["genre"], "podcast")

    def test_watch_avatars_are_public_ids_and_belong_to_the_same_owner(self) -> None:
        channel = "UC0123456789012345678901"
        picture = "ytc/AbC234_D1-a"
        url = "https://yt3.ggpht.com/" + picture + "=s68-c-k-c0x00ffffff-no-rj"
        self.assertEqual(extractor._watch_avatar(url), picture)
        self.assertEqual(extractor._watch_avatar(url.replace("=s68", "=w88-h88")), picture)
        self.assertEqual(extractor._watch_avatar(url.removeprefix("https:")), picture)
        self.assertEqual(extractor._watch_avatar(url.replace("ggpht", "googleusercontent")), picture)
        for bad in (url + "?sig=secret", url + "#private", url.replace("https", "http"),
                    url.replace("ggpht.com", "ggpht.com.invalid"), url.replace("ytc", ".."), None, 1):
            self.assertIsNone(extractor._watch_avatar(bad))
        entry = dict(id="AbCdEf123_-", title="Sample", channel_id=channel)
        self.assertEqual(extractor._watch_video(entry, {channel: picture})["avatarID"], picture)
        self.assertNotIn("avatarID", extractor._watch_video(entry, {"other": picture}))
        clip = entry | {"url": "https://www.youtube.com/shorts/AbCdEf123_-",
                        "thumbnails": [{"url": "//i.ytimg.com/vi/Other456_X-/oar3.jpg"},
                                       {"url": "//i.ytimg.com/vi_webp/AbCdEf123_-/oar1.webp?sqp=must-not-leak"}]}
        row = extractor._watch_video(clip)
        self.assertEqual(row["portrait"], "oar1")
        self.assertNotIn("must-not-leak", json.dumps(row))
        values = extractor._watch_comments([dict(id="a", text="Hi", author_thumbnail=url)], 5)
        self.assertEqual(values[0]["avatarID"], picture)
        self.assertNotIn("https", json.dumps(values))

    def test_watch_listing_creator_respects_owner_and_video_across_layouts(self) -> None:
        channel, other = "UC" + "a" * 22, "UC" + "b" * 22
        video = {"id": "sampleFilm1", "title": "A video"}
        name = "Sample channel"
        token = "ytc/RealChannel123"
        url = "https://yt3.ggpht.com/" + token + "=s68-c-k-c0x00ffffff-no-rj-mo,authuser=0"
        command = {"browseEndpoint": {"browseId": channel}}
        text = {"content": name, "commandRuns": [{"onTap": {"innertubeCommand": command}}]}
        portrait = {"avatar": {"avatarViewModel": {"image": {"sources": [{"url": url}]}}},
                    "rendererContext": {"commandContext": {"onTap": {"innertubeCommand": command}}}}
        modern = {"contentId": video["id"], "metadata": {"lockupMetadataViewModel": {
            "image": {"decoratedAvatarViewModel": portrait},
            "metadata": {"contentMetadataViewModel": {
                "metadataRows": [{"metadataParts": [{"text": text}]}]}}}}}
        legacy = {"videoId": video["id"], "ownerText": {"runs": [{"text": name, "navigationEndpoint": command}]},
                  "channelThumbnail": {"thumbnails": [{"url": url}]}}
        for renderer in (modern, legacy):
            item, pictures = video.copy(), {}
            extractor._watch_listing_creator(item, renderer, pictures)
            row = extractor._watch_video(item, pictures)
            self.assertEqual((row["channelID"], row["creator"], row["avatarID"]), (channel, name, token))
            for wrong in ({"channel_id": other}, {"id": "sampleFilm2"}, {"ie_key": "YoutubeTab"}):
                mismatched, pictures = video | wrong, {}
                extractor._watch_listing_creator(mismatched, renderer, pictures)
                self.assertEqual(mismatched, video | wrong)
                self.assertFalse(pictures)
        portrait["rendererContext"]["commandContext"]["onTap"]["innertubeCommand"] = {
            "browseEndpoint": {"browseId": other}}
        pictures = {}
        extractor._watch_listing_creator(video, modern, pictures)
        self.assertFalse(pictures)

    def test_watch_search_rejects_transport_options_and_invalid_queries(self) -> None:
        for change in ({"page": True}, {"page": -1}, {"page": 5}, {"query": "\n"},
                       {"query": "https://host.invalid/path?sig=secret"}, {"query": "🎥" * 76},
                       {"query": " "}, {"query": None}, {"cookies": "unexpected"}, {"download": True}):
            with self.subTest(change=change), self.assertRaises(extractor.SafeExtractionFailure):
                extractor.watch_search({"query": "film", **change}, ydl_factory=_FakePlaylistYoutubeDL)

    def test_watch_shorts_uses_only_a_public_tag_and_discards_thumbnail_queries(self) -> None:
        class Collection(_FakePlaylistYoutubeDL):
            def extract_info(self, url, *, download):
                info = super().extract_info(url, download=download)
                info["entries"][0].update(
                    view_count=2_432, timestamp=1_734_480_000, uploader_id="@nature",
                    thumbnails=[{"url": "https://i.ytimg.com/vi/AbCdEf123_-/oar2.jpg?sqp=must-not-leak"}])
                info["entries"][3]["url"] = "https://www.youtube.com/watch?v=MnOpQr456_-"
                return info
        rows = extractor.watch_search({"query": "nature", "shorts": True}, ydl_factory=Collection)
        self.assertEqual(Collection.last_url, "https://www.youtube.com/hashtag/nature/shorts")
        self.assertEqual(Collection.last_options["playlistend"], 12)
        self.assertEqual([r["id"] for r in rows], ["AbCdEf123_-"])
        self.assertEqual(rows[0]["portrait"], "oar2")
        self.assertEqual(rows[0]["views"], 2432)
        self.assertEqual(rows[0]["handle"], "@nature")
        self.assertTrue(rows[0]["publishedAt"].endswith("Z"))
        self.assertNotIn("must-not-leak", json.dumps(rows))
        for term in ("../../evil", "a/b", "?s=test", "x" * 49, "a space"):
            with self.assertRaises(extractor.SafeExtractionFailure):
                extractor.watch_search({"query": term, "shorts": True}, ydl_factory=Collection)

    def test_watch_channel_binds_rows_to_requested_owner_and_tab(self) -> None:
        channel = "UC0123456789012345678901"

        class Uploads(_FakePlaylistYoutubeDL):
            def extract_info(self, url, *, download):
                info = super().extract_info(url, download=download)
                info.update(channel_id=channel, uploader_id="@owner")
                info["entries"][3].update(url="https://www.youtube.com/watch?v=MnOpQr456_-")
                info["entries"].append(dict(info["entries"][3], id="NotOwner123", channel_id="UC" + "A" * 22))
                return info

        for shorts in (True, False):
            tab = "shorts" if shorts else "videos"
            result = channel_page.watch_channel({"channel": channel, "tab": tab, "page": 1}, ydl_factory=Uploads)
            items = result["items"]
            self.assertEqual(result["tab"], tab)
            self.assertEqual(result["channel"], channel)
            self.assertEqual(Uploads.last_url, f"https://www.youtube.com/channel/{channel}/" +
                             ("shorts" if shorts else "videos"))
            self.assertEqual(Uploads.last_options["playliststart"], 13 if shorts else 21)
            self.assertEqual(Uploads.last_options["playlistend"], 25 if shorts else 41)
            self.assertEqual([row["id"] for row in items], ["AbCdEf123_-" if shorts else "MnOpQr456_-"])
            self.assertEqual(items[0]["channelID"], channel)
            self.assertEqual(items[0]["handle"], "@owner")
            self.assertNotIn("must-not-leak", json.dumps(items))
        for change in ({"channel": "@owner"}, {"channel": "UC" + "X" * 22}, {"channel": channel + "/.."},
                       {"page": True}, {"page": 5}, {"shorts": 1}, {"cookies": "unknown"}):
            with self.subTest(change=change), self.assertRaises(extractor.SafeExtractionFailure):
                channel_page.watch_channel({"channel": channel, **change}, ydl_factory=Uploads)

    def test_watch_home_keeps_creator_channel_shelves_separate_from_video_bylines(self):
        owner, studio, podcast = ("UC" + name * 21 + "A" for name in "ABC")

        def card(key, name):
            return {"gridChannelRenderer": {
                "channelId": key, "title": {"simpleText": name},
                "navigationEndpoint": {"browseEndpoint": {"browseId": key, "canonicalBaseUrl": "/@" + name},
                                       "clickTrackingParams": "must-not-leak"},
                "thumbnail": {"thumbnails": [{"url": "//yt3.googleusercontent.com/studio_image=s88-c-k"}]},
                "subscriberCountText": {"simpleText": "1.31M subscribers"}}}

        def shelf(title, items):
            return {"shelfRenderer": {"title": {"runs": [{"text": title}]},
                                      "content": {"horizontalListRenderer": {"items": items}}}}

        one = card(studio, "Studio")
        two = card(podcast, "Podcast")
        del two["gridChannelRenderer"]["subscriberCountText"]
        two["gridChannelRenderer"]["videoCountText"] = {"simpleText": "93 videos"}
        two["gridChannelRenderer"]["thumbnail"] = {"thumbnails": [{"url": "https://elsewhere.test/must-not-leak"}]}
        mismatch = card(podcast, "Wrong")
        mismatch["gridChannelRenderer"]["channelId"] = studio
        nested = {"videoRenderer": {"owner": card(podcast, "Byline")}}
        videos = [{"lockupViewModel": {"contentType": "LOCKUP_CONTENT_TYPE_VIDEO", "contentId": str(i)}}
                  for i in range(42)]
        items = [shelf("Uploads", videos[:3] + [nested]),
                 shelf("🔥 Team", [None, {}, card(owner, "Owner"), mismatch, one, one]),
                 shelf("More", videos[3:]), shelf("Podcasts", [one, two]), shelf("Duplicate", [two])]
        with channel_page.YoutubeDL({"quiet": True, "skip_download": True}) as ydl:
            ie = channel_page.YoutubeTabIE(ydl)
            ie._extract_lockup_view_model = lambda item: {"id": item["contentId"]}
            movies, groups = channel_page._home(ie, items, owner)
            self.assertEqual(len(movies), 36)
            self.assertEqual([(g["title"], g["after"]) for g in groups], [("🔥 Team", 3), ("Podcasts", 36)])
            self.assertEqual([c["id"] for g in groups for c in g["channels"]], [studio, podcast])
            first, last = (group["channels"][0] for group in groups)
            self.assertEqual((first["name"], first["handle"], first["avatarID"], first["followers"]),
                             ("Studio", "@Studio", "studio_image", 1_310_000))
            self.assertIsNone(last["avatarID"])
            self.assertIsNone(last["followers"])
            self.assertNotIn("must-not-leak", json.dumps(groups))
            self.assertEqual(channel_page._home(ie, [shelf("Empty", [nested])], owner), ([], []))
            links = [card("UC" + str(i).zfill(21) + "A", "Other") for i in range(60)]
            movies, groups = channel_page._home(ie, [shelf("", links)], owner)
            self.assertEqual(movies, [])
            self.assertEqual(len(groups[0]["channels"]), 48)
            self.assertEqual(groups[0]["after"], 0)

    def test_channel_art_about_links_and_post_polls_do_not_copy_renderer_commands(self) -> None:
        owner = "UC" + "A" * 22
        header = {"metadata": {"contentMetadataViewModel": {"metadataRows": [
            {"metadataParts": [{"accessibilityLabel": "21.5 million subscribers"},
                               {"text": {"content": "560 videos"}}]}]}}}
        profile = channel_page._read_header({
            "channel": "Public channel", "uploader_id": "@owner", "channel_is_verified": True,
            "thumbnails": [
                {"url": "https://yt3.googleusercontent.com/artwork123=s88", "id": "avatar_uncropped"},
                {"url": "https://yt3.ggpht.com/banner9876=w1600", "id": "banner_uncropped"},
            ]}, header, ["featured", "videos", "community", "playables"])
        self.assertEqual(profile["followers"], 21_500_000)
        self.assertEqual(profile["videoCount"], 560)
        self.assertEqual(profile["tabs"], ["home", "videos", "posts"])
        self.assertEqual([profile["avatarID"], profile["bannerID"]], ["artwork123", "banner9876"])
        self.assertIsNone(channel_page._art("https://yt3.ggpht.com/artwork123?sig=untrusted"))
        about = {"aboutChannelViewModel": {"channelId": owner, "links": [
            {"channelExternalLinkViewModel": {"title": {"content": "Contact"}, "link": {"content": url},
                                                "navigationEndpoint": {"url": "https://example.org?tracking"}}}
            for url in ["example.com/@creator?lang=en", "https://example.com?sig=private",
                        "http://example.com", "https://name:pass@example.com", "data:image/png"] ]}}
        self.assertEqual(channel_page._read_about(about, owner)["links"],
                         [{"name": "Contact", "address": "https://example.com/@creator"}])
        with self.assertRaises(extractor.SafeExtractionFailure):
            channel_page._read_about(about, "UC" + "B" * 22)
        post = {"postId": "Ug0123456789", "authorEndpoint": {"browseEndpoint": {"browseId": owner}},
                "contentText": {"runs": [{"text": "See https://youtu.be/AbCdEf123_-"}]},
                "backstageAttachment": {"pollRenderer": {"choices": [
                    {"text": {"simpleText": "Option 1"}, "selectServiceEndpoint": {"private": "not-for-app"}},
                    {"text": "Option 2"}]}}}
        posts = channel_page._read_posts([{"backstagePostRenderer": post}] * 2, owner)
        self.assertEqual(len(posts), 1)
        self.assertEqual(posts[0]["video"], "AbCdEf123_-")
        self.assertEqual(posts[0]["choices"], ["Option 1", "Option 2"])
        self.assertNotIn("not-for-app", json.dumps(posts))
        self.assertFalse(channel_page._read_posts({"backstagePostRenderer": post}, "UC" + "B" * 22))

    def test_channel_sorting_and_playlists_require_exact_choices(self) -> None:
        selected = {"content": {"richGridRenderer": {
            "header": [{"chipViewModel": {"text": "Popular", "selected": True}}]}}}
        channel_page._sort_grid(None, None, {}, {}, selected, "popular")
        with self.assertRaises(extractor.SafeExtractionFailure):
            channel_page._sort_grid(None, None, {}, {}, selected, "oldest")
        thumbnail = {"image": {"sources": [{"url": "https://i.ytimg.com/vi/AbCdEf123_-/hqdefault.jpg"}]},
                     "badges": [{"thumbnailBadgeViewModel": {"text": "5"}}]}
        item = {"contentId": "PLabcdefgh", "contentType": "LOCKUP_CONTENT_TYPE_PLAYLIST",
                "metadata": {"lockupMetadataViewModel": {"title": {"content": "My playlist"}}},
                "contentImage": {"collectionThumbnailViewModel": {
                    "primaryThumbnail": {"thumbnailViewModel": thumbnail}}}}
        rows = channel_page._read_playlists([{"lockupViewModel": candidate} for candidate in
                                             [item, dict(item, contentId="PL/invalid"), item]])
        self.assertEqual(rows, [{"id": "PLabcdefgh", "title": "My playlist", "cover": "AbCdEf123_-", "count": 5}])
        for bad in ({"tab": "home", "page": 1}, {"tab": "playlist", "playlist": "PL/invalid"},
                    {"tab": "playlists", "sort": "popular"}, {"tab": "posts", "sort": "oldest"}):
            with self.assertRaises(extractor.SafeExtractionFailure):
                channel_page.watch_channel({"channel": "UC" + "A" * 22, **bad}, ydl_factory=_FakePlaylistYoutubeDL)

    def test_only_explicit_watch_captions_build_original_webvtt_without_changing_downloads(self) -> None:
        from copy import deepcopy
        from yt_dlp.extractor.youtube import YoutubeIE, _video

        video_id = "AbCdEf123_-"
        base = "https://www.youtube.com/api/timedtext?v=" + video_id + "&lang="
        languages = [{"languageCode": f"x{index}", "languageName": {"simpleText": "Example"}}
                     for index in range(150)]
        captions = [{"languageCode": "en", "vssId": "a.en", "kind": "asr", "baseUrl": base + "en",
                     "isTranslatable": True, "name": {"simpleText": "English (auto-generated)"}},
                    {"languageCode": "es", "vssId": ".es", "baseUrl": base + "es",
                     "name": {"simpleText": "Spanish"}}]
        # Run the bundled reader's real caption builder. No network, downloaded
        # packages, JavaScript or live player data are required.
        provider_calls = []
        response = {"videoDetails": {"videoId": video_id, "title": "Clip", "lengthSeconds": "60", "isPrivate": False},
                    "streamingData": {_video.STREAMING_DATA_CLIENT_NAME: "visionos",
                                      _video.STREAMING_DATA_INNERTUBE_CONTEXT: {"client": {"clientName": "VISIONOS"}},
                                      _video.STREAMING_DATA_FETCH_SUBS_PO_TOKEN: lambda **kwargs: provider_calls.append(True)},
                    "captions": {"playerCaptionsTracklistRenderer": {"captionTracks": captions}}}
        menu = {"captions": {"playerCaptionsTracklistRenderer": {"translationLanguages": languages}}}
        original = YoutubeIE._SUBTITLE_FORMATS
        def read(**kwargs):
            with extractor._watch_video_client(extractor._options(extractor._SafeLogger())) as ydl:
                extractor._watch_artwork(ydl, search=False, **kwargs)
                reader = ydl.get_info_extractor("Youtube")
                with (patch.object(ydl, "urlopen", side_effect=AssertionError("network access")),
                      patch.object(reader, "_download_initial_webpage", return_value=None),
                      patch.object(reader, "_download_initial_data", return_value={"contents": {}}),
                      patch.object(reader, "_get_requested_clients", return_value=["visionos"]),
                      patch.object(YoutubeIE, "_extract_player_responses", return_value=(deepcopy([menu, response]), {})),
                      patch.object(reader, "_list_formats", return_value=([], "not_live", [{"vcodec": "avc1"}], {}))):
                    info = reader._real_extract("https://www.youtube.com/watch?v=" + video_id)
            return info, [item for key in ("subtitles", "automatic_captions")
                          for variants in info[key].values() for item in variants]

        hints = set()
        self.assertEqual(read(related=(video_id, []), caption_hints=hints)[1], [])
        self.assertEqual(hints, {video_id})
        self.assertEqual(read(reply_links={})[1], [])
        self.assertEqual(provider_calls, [])
        info, tracks = read(caption_only=True)
        self.assertGreater(len(tracks), 0)
        self.assertLessEqual(len(tracks), 3)
        self.assertTrue(all(t["ext"] == "vtt" and "tlang=" not in t["url"] for t in tracks))
        for language in ("en", "es"):
            self.assertIn("lang=" + language, extractor._watch_caption(info, video_id, language))
        # Follow the actual public bridge for an HLS-only title. The CC read
        # must not fetch the manifest again just to find its text track.
        response["microformat"] = {"playerMicroformatRenderer": {"isUnlisted": False}}
        command = {"action": "watch_caption", "id": video_id, "language": "es"}
        with (patch.object(extractor.YoutubeDL, "urlopen", side_effect=AssertionError("network access")),
              patch.object(YoutubeIE, "_download_initial_webpage", return_value=None),
              patch.object(YoutubeIE, "_download_initial_data", return_value={"contents": {}}),
              patch.object(YoutubeIE, "_get_requested_clients", return_value=["visionos"]),
              patch.object(YoutubeIE, "_extract_player_responses", return_value=(deepcopy([menu, response]), {})),
              patch.object(YoutubeIE, "_list_formats", return_value=([], "not_live", [], {}))):
            result = json.loads(illucet_bridge.handle_public_watch_request(json.dumps(command)))
            self.assertTrue(result.get("ok"), result.get("error"))
            self.assertEqual(result["data"]["id"], video_id)
            self.assertIn("lang=es", result["data"]["url"])
            for extra in ({"cookiefile": "private"}, {"engine_preferences": {}}, {"fullCatalog": 1}):
                bad = json.loads(illucet_bridge.handle_public_watch_request(json.dumps(command | extra)))
                self.assertFalse(bad["ok"])
        self.assertEqual(original, YoutubeIE._SUBTITLE_FORMATS)
        self.assertGreater(len(original), 1)

    def test_watch_stream_has_no_account_and_only_uses_matching_public_combined_media(self) -> None:
        request = {"action": "watch_stream", "id": "AbCdEf123_-"}
        movie = dict(protocol="https", ext="mp4", height=360, acodec="mp4a.40.2", vcodec="avc1.64001F",
                     url="https://example.googlevideo.com/videoplayback", http_headers={"User-Agent": "fixture"})
        data = dict(id=request["id"], availability="public", formats=[
            movie, dict(movie, protocol="m3u8_native", height=720, url="https://host.googlevideo.com/index.m3u8"),
            dict(movie, height=1080, url="https://unrelated.invalid/videoplayback"),
            dict(movie, height=1080, acodec="none"), dict(movie, height=1080, has_drm=True)])

        class Sources(_FakePlaylistYoutubeDL):
            def extract_info(self, url, *, download, process=True):
                assert not download
                assert url == "https://www.youtube.com/watch?v=AbCdEf123_-"
                return data

        response = extractor.watch_stream(request, ydl_factory=Sources)
        self.assertEqual([source["height"] for source in response["sources"]], [720, 360])
        self.assertNotIn("captionURL", response["sources"][0])
        self.assertNotIn("canExpand", response)
        published = "https://www.youtube.com/api/timedtext?v=AbCdEf123_-&fmt=vtt&lang=en"
        other = published.replace("lang=en", "lang=es")
        data["subtitles"] = {"es": [dict(ext="vtt", url=other)]}
        data["automatic_captions"] = {"en-orig": [dict(ext="vtt", url=published)]}
        with patch.object(extractor, "_watch_caption", side_effect=AssertionError("eager caption lookup")):
            self.assertNotIn("timedtext", json.dumps(extractor.watch_stream(request, ydl_factory=Sources)))
        cc = dict(request, action="watch_caption")
        self.assertEqual(extractor.watch_caption(cc, ydl_factory=Sources), {"id": request["id"], "url": published})
        self.assertEqual(extractor.watch_caption(dict(cc, language="es"), ydl_factory=Sources)["url"], other)
        for change in (dict(age_limit=18), dict(availability="private"), dict(has_drm=True)):
            with patch.dict(data, change):
                self.assertNotIn("url", extractor.watch_caption(cc, ydl_factory=Sources))
        with patch.dict(data, {"id": "ZbCdEf123_-"}), self.assertRaises(extractor.SafeExtractionFailure):
            extractor.watch_caption(cc, ydl_factory=Sources)
        with self.assertRaises(extractor.SafeExtractionFailure):
            extractor.watch_caption(dict(cc, cookiefile="invalid"), ydl_factory=Sources)
        del data["automatic_captions"]
        for invalid in (published.replace("youtube.com", "example.com"), published.replace("vtt", "json3"),
                        published + "&v=AbCdEf123_-", published.replace("AbCdEf123_-", "ZbCdEf123_-"),
                        published + "&tlang=ru", published.replace("api/timedtext", "watch")):
            data["subtitles"] = {"en": [dict(ext="vtt", url=invalid)]}
            self.assertIsNone(extractor.watch_caption(cc, ydl_factory=Sources).get("url"))
        data["subtitles"] = {"en": [dict(ext="vtt", url=published, http_headers={"Authorization": "fixture"})]}
        self.assertIsNone(extractor.watch_caption(cc, ydl_factory=Sources).get("url"))
        with self.assertRaises(extractor.SafeExtractionFailure):
            extractor.watch_stream(dict(request, language="en&v=other"), ydl_factory=Sources)
        self.assertNotIn("User-Agent", json.dumps(response))
        self.assertNotIn("cookiefile", Sources.last_options)
        with patch.dict(data, {"playable_in_embed": False}):
            native = extractor.watch_stream(request, ydl_factory=Sources)
            self.assertEqual([row["height"] for row in native["sources"]], [720, 360])
            self.assertTrue(all(row["allowsEmbedding"] is False for row in native["sources"]))
            self.assertNotIn("canExpand", native)
            with patch.dict(data, {"formats": [dict(movie, has_drm=True)]}):
                with self.assertRaises(extractor.SafeExtractionFailure) as raised:
                    extractor.watch_stream(request, ydl_factory=Sources)
                self.assertEqual(raised.exception.code, "embedding_disabled")
                self.assertFalse(raised.exception.retryable)
        second = dict(movie, height=240, url="https://example.googlevideo.com/other.mp4")
        with patch.dict(data, {"formats": [movie, movie, second]}):
            native = extractor.watch_stream(request, ydl_factory=Sources)
            self.assertEqual([row["url"] for row in native["sources"]], [movie["url"], second["url"]])
        later = extractor.time.time() + 60
        with patch.dict(data, {"formats": [dict(movie, available_at=later), second]}):
            native = extractor.watch_stream(request, ydl_factory=Sources)
            self.assertEqual([row["url"] for row in native["sources"]], [second["url"], movie["url"]])
            self.assertEqual(native["sources"][1]["availableAt"], later)
        with patch.dict(data, {"formats": [movie, movie]}):
            self.assertEqual(len(extractor.watch_stream(request, ydl_factory=Sources)["sources"]), 1)
        for change in (dict(age_limit=18), dict(availability="private"),
                       dict(is_live=True), dict(has_drm=True)):
            original = dict(data)
            data.update(change)
            blocked = extractor.watch_stream(request, ydl_factory=Sources)
            self.assertEqual(blocked["sources"], [])
            self.assertNotIn("retryable", blocked)
            data.clear()
            data.update(original)
        data["formats"] = [dict(movie, acodec="none")]
        self.assertTrue(extractor.watch_stream(request, ydl_factory=Sources)["retryable"])
        self.assertEqual(Sources.last_options["extractor_args"]["youtube"]["player_client"], ["visionos"])
        full = extractor.watch_stream(dict(request, fullCatalog=True), ydl_factory=Sources)
        self.assertNotIn("retryable", full)
        self.assertNotIn("player_client", Sources.last_options["extractor_args"]["youtube"])
        self.assertNotIn("cookiefile", Sources.last_options)
        with self.assertRaises(extractor.SafeExtractionFailure):
            extractor.watch_stream(dict(request, fullCatalog="1"), ydl_factory=Sources)
        data["formats"][0]["has_drm"] = True
        self.assertNotIn("retryable", extractor.watch_stream(request, ydl_factory=Sources))
        with self.assertRaises(extractor.SafeExtractionFailure):
            extractor.watch_stream(dict(request, account_cookies=[]), ydl_factory=Sources)
        data.update(id="ZbCdEf123_-")
        with self.assertRaises(extractor.SafeExtractionFailure):
            extractor.watch_stream(request, ydl_factory=Sources)

    def test_watch_catalog_expansion_requires_public_unbound_formats(self) -> None:
        request = {"action": "watch_stream", "id": "AbCdEf123_-"}
        playable = dict(protocol="https", ext="mp4", height=360, acodec="mp4a", vcodec="avc1",
                        url="https://example.googlevideo.com/movie.mp4")

        def resolve(*rows, **metadata):
            class Sources(_FakePlaylistYoutubeDL):
                def extract_info(self, url, *, download):
                    assert not download
                    info = dict(id=request["id"], availability="public", formats=list(rows))
                    return dict(info, **metadata)
            return extractor.watch_stream(request, ydl_factory=Sources)

        ready = resolve(playable)
        self.assertIs(ready.get("canExpand"), True)
        self.assertNotIn("retryable", ready)
        retryable = resolve(dict(playable, vcodec="vp9"))
        self.assertIs(retryable.get("retryable"), True)
        self.assertNotIn("canExpand", retryable)
        unlisted = resolve(playable, availability="unlisted")
        self.assertEqual(unlisted["sources"], ready["sources"])
        self.assertNotIn("canExpand", unlisted)
        self.assertNotIn("retryable", resolve(dict(playable, vcodec="vp9"), availability="unlisted"))
        for change in ({"availability": "private"}, {"age_limit": 18},
                       {"availability": "private", "playable_in_embed": False},
                       {"is_live": True}, {"live_status": "is_upcoming"}, {"live_status": "post_live"},
                       {"has_drm": True}, {"cookies": "must-not-leak"}, {"request_data": b"fixture"},
                       {"http_headers": {"Cookie": "must-not-leak"}}):
            with self.subTest(metadata=list(change)):
                self.assertEqual(resolve(playable, **change), {"id": request["id"], "sources": []})
        for change in ({"cookies": "must-not-leak"}, {"request_data": b"fixture"}, {"has_drm": True},
                       {"http_headers": {" aUThorization ": "must-not-leak"}},
                       {"http_headers": {"Cookie": "must-not-leak"}},
                       {"http_headers": {"Proxy-Authorization": "must-not-leak"}}):
            with self.subTest(format_fields=list(change)):
                bound = dict(playable, **change, url="https://example.googlevideo.com/other.mp4", height=1080)
                self.assertEqual(resolve(bound), {"id": request["id"], "sources": []})
                self.assertEqual(resolve(playable, bound), {"id": request["id"], "sources": ready["sources"]})

    def test_watch_missing_availability_can_only_repeat_the_quick_check(self) -> None:
        request = {"action": "watch_stream", "id": "AbCdEf123_-"}
        row = dict(protocol="https", ext="mp4", height=360, acodec="mp4a", vcodec="avc1",
                   url="https://example.googlevideo.com/movie.mp4")
        data = dict(id=request["id"], formats=[row])

        class Sources(_FakePlaylistYoutubeDL):
            def extract_info(self, url, *, download):
                assert not download
                return data

        empty = {"id": request["id"], "sources": []}
        with self.assertRaises(extractor.SafeExtractionFailure) as caught:
            extractor.watch_stream(request, ydl_factory=Sources)
        self.assertEqual(caught.exception.code, "incomplete_availability")
        self.assertTrue(caught.exception.retryable)
        self.assertEqual(extractor.watch_stream(dict(request, fullCatalog=True), ydl_factory=Sources), empty)
        for change in ({"availability": "needs_auth"}, {"availability": "subscriber_only"},
                       {"playable_in_embed": False}, {"age_limit": 18}, {"is_live": True},
                       {"entries": []}, {"has_drm": True}, {"cookies": "session"}, {"formats": []},
                       {"formats": [dict(row, has_drm=True)]}, {"formats": [row, dict(row, cookies="session")]}):
            with self.subTest(fields=list(change)), patch.dict(data, change):
                self.assertEqual(extractor.watch_stream(request, ydl_factory=Sources), empty)

    def test_watch_hls_uses_one_verified_master_or_keeps_the_combined_fallback(self) -> None:
        request = {"action": "watch_stream", "id": "AbCdEf123_-"}
        base = "https://media.googlevideo.com/"
        master = base + "playlist/index.m3u8"
        video = dict(protocol="m3u8_native", ext="mp4", vcodec="avc1.640028", acodec="none",
                     height=1080, manifest_url=master, url=base + "video.m3u8", available_at=12)
        audio = dict(protocol="m3u8_native", ext="m4a", vcodec="none", acodec="mp4a.40.2",
                     manifest_url=master, url=base + "audio.m3u8", available_at=18)
        direct = dict(protocol="https", ext="mp4", vcodec="avc1.4d401e", acodec="mp4a.40.2",
                      height=360, url=base + "movie.mp4")

        def resolve(*rows):
            class Sources(_FakePlaylistYoutubeDL):
                def extract_info(self, url, *, download):
                    return dict(id=request["id"], availability="public", formats=[direct, *rows])
            return extractor.watch_stream(request, ydl_factory=Sources)["sources"]

        choices = resolve(video, dict(video, height=720), audio)
        self.assertEqual(choices[0], {"url": master, "height": 1080, "hls": True, "availableAt": 18})
        self.assertEqual(choices[1:], resolve())
        self.assertEqual(resolve(dict(video, width=1080, height=1920), audio), choices)
        self.assertEqual(resolve(dict(direct, width=720, height=1280))[0]["height"], 720)
        for width, height in [(1440, 2560), (1920, 1280), (3840, 2160), (2560, 1176)]:
            self.assertEqual(resolve(dict(video, width=width, height=height), audio)[0]["height"], min(width, height))
        for width, height in [(0, 720), (2161, 3840), (99999, 1280), (None, 1920)]:
            self.assertEqual(resolve(dict(video, width=width, height=height), audio), resolve())
        self.assertEqual(resolve(video), resolve())
        self.assertEqual(resolve(audio), resolve())
        for extra in (dict(manifest_url=base + "other.m3u8"), dict(url="https://example.org/track.m3u8"),
                      dict(has_drm=True), dict(cookies=":private"), dict(hls_aes={}), dict(available_at=-1),
                      dict(http_headers={"Authorization": "fixture"})):
            self.assertEqual(resolve(video, dict(audio, **extra)), resolve())
        self.assertEqual(resolve(video, audio, dict(video, height=720, has_drm=True)), resolve())
        unrelated = "https://example.org/playlist.m3u8"
        self.assertEqual(resolve(dict(video, manifest_url=unrelated), dict(audio, manifest_url=unrelated)), resolve())

    def test_watch_only_pairs_complete_public_tracks_from_the_same_result(self) -> None:
        request = {"action": "watch_stream", "id": "AbCdEf123_-"}
        base = "https://host.googlevideo.com/videoplayback?id=match"
        video = dict(protocol="https", ext="mp4", width=1920, height=1080, vcodec="avc1.64001F",
                     acodec="none", url=base + "&itag=137", available_at=1)
        audio = dict(protocol="https", ext="m4a", vcodec="none", acodec="mp4a.40.2", language="en",
                     url=base + "&itag=140", available_at=3)
        raw = dict(id=request["id"], availability="public", formats=[video, audio])

        class Sources(_FakePlaylistYoutubeDL):
            def extract_info(self, url, *, download):
                assert not download
                return raw

        def sources(*rows, full_catalog=False):
            raw["formats"] = list(rows)
            reply = extractor.watch_stream(dict(request, fullCatalog=full_catalog), ydl_factory=Sources)
            if full_catalog:
                self.assertNotIn("canExpand", reply)
                self.assertNotIn("retryable", reply)
            return reply["sources"]

        self.assertEqual(sources(video, audio, dict(audio, language="fr", url=base + "&itag=other")),
                         [dict(url=video["url"], audioURL=audio["url"], hls=False, height=1080, availableAt=3)])
        better = dict(audio, url=base + "&itag=141")
        unrelated = dict(better, url=base.replace("match", "other") + "&itag=140")
        self.assertEqual(sources(video, audio, better, unrelated)[0]["audioURL"], better["url"])
        self.assertEqual(sources(video), [])
        self.assertEqual(sources(audio), [])
        for invalid in (dict(video_id="MnOpQr456_-"), dict(available_at=-1), dict(fragments=[]),
                        dict(cookies="private"), dict(http_headers={"Cookie": "x"}), dict(has_drm=True),
                        dict(url="https://example.com/media"), dict(url=base + "&range=2-4"),
                        dict(url=base.replace("match", "mismatch")), dict(protocol="http_dash_segments"),
                        dict(url=base + "&v=MnOpQr456_-"), dict(manifest_url=base), dict(preference=-10)):
            self.assertEqual(sources(video, dict(audio, **invalid)), [])
            self.assertEqual(sources(dict(video, **invalid), audio), [])
        self.assertEqual(sources(video, dict(audio, url=video["url"])), [])
        self.assertEqual(sources(dict(video, vcodec="vp9"), audio), [])
        self.assertEqual(sources(video, dict(audio, acodec="opus")), [])
        combined = dict(video, acodec="mp4a", height=360, url=base + "&itag=18")
        self.assertNotIn("audioURL", sources(video, audio, combined)[0])
        hls = dict(combined, protocol="m3u8_native", height=1080, url="https://host.googlevideo.com/live.m3u8")
        quick = sources(hls, combined, video, audio)
        self.assertEqual([item["url"] for item in quick], [hls["url"], combined["url"]])
        pair = sources(video, audio)[0]
        self.assertEqual(sources(combined, video, audio), [quick[1], pair])
        self.assertEqual(sources(hls, video, audio), [quick[0], pair])
        self.assertEqual(sources(hls, video, dict(audio, cookies="fixture")), [quick[0]])
        self.assertEqual(sources(combined, video, dict(audio, url=combined["url"])), [quick[1]])
        delayed = dict(combined, available_at=time.time() + 120)
        self.assertEqual(sources(delayed, video, audio)[0], pair)
        self.assertEqual(sources(hls, combined, video, audio, full_catalog=True), quick)
        self.assertEqual(sources(hls, video, audio, full_catalog=True), [quick[0], pair])
        self.assertEqual(sources(combined, video, audio, full_catalog=True), [quick[1], pair])
        self.assertEqual(sources(delayed, video, audio, full_catalog=True)[0], pair)
        self.assertEqual(sources(hls, combined, video, full_catalog=True), quick)
        self.assertEqual(sources(hls, combined, video, dict(audio, cookies="fixture"), full_catalog=True), quick)
        with patch.dict(raw, {"playable_in_embed": False}):
            for full in (False, True):
                self.assertEqual(sources(video, audio, full_catalog=full), [dict(pair, allowsEmbedding=False)])
                with self.assertRaises(extractor.SafeExtractionFailure) as raised:
                    sources(video, full_catalog=full)
                self.assertEqual(raised.exception.code, "embedding_disabled")
        for fields in (dict(availability="private"), dict(availability="unlisted"),
                       dict(age_limit=18), dict(has_drm=True)):
            with patch.dict(raw, fields):
                self.assertEqual(sources(video, audio), [])
                self.assertEqual(sources(video, audio, full_catalog=True), [])

    def test_watch_related_reuses_the_exact_guest_page_and_validates_cards(self) -> None:
        current = "AbCdEf123_-"
        movie = "MnOpQr456_-"
        short = "ZbCdEf123_-"
        channel = "UC" + "A" * 22

        def lockup(video_id):
            return dict(contentId=video_id, contentType="LOCKUP_CONTENT_TYPE_VIDEO",
                        rendererContext={"commandContext": {"onTap": {"innertubeCommand": {
                            "watchEndpoint": {"videoId": video_id},
                            "commandMetadata": {"webCommandMetadata": {"url": "/watch?v=" + video_id}},
                            "trackingParams": "must-not-leak"}}}},
                        metadata={"lockupMetadataViewModel": {
                            "title": {"content": "Public recommendation"},
                            "metadata": {"contentMetadataViewModel": {"metadataRows": [{"metadataParts": [
                                {"text": {"content": "Public creator", "commandRuns": [{"onTap": {"innertubeCommand": {
                                    "browseEndpoint": {"browseId": channel}}}}]}},
                                {"text": {"content": "1,234 views"}}, {"text": {"content": "3 days ago"}},
                            ]}]}}}}, contentImage={"thumbnailViewModel": {"overlays": [
                                {"thumbnailBottomOverlayViewModel": {"badges": [
                                    {"thumbnailBadgeViewModel": {"text": "17:46"}}]}}]}})

        clip = {"shortsLockupViewModel": {"entityId": "shorts-shelf-item-" + short,
                "onTap": {"innertubeCommand": {"reelWatchEndpoint": {"videoId": short}}},
                "thumbnail": {"sources": [{"url": f"https://i.ytimg.com/vi/{short}/oar1.jpg?must-not-leak"}]},
                "overlayMetadata": {"primaryText": {"content": "Public Short"}, "secondaryText": {"content": "2K views"}}}}
        rows = [{"lockupViewModel": lockup(movie)}, {"reelShelfRenderer": {"items": [clip]}},
                {"lockupViewModel": lockup(movie)}, {"lockupViewModel": lockup(current)},
                {"shortsLockupViewModel": dict(clip["shortsLockupViewModel"], entityId="shorts-shelf-item-" + movie)},
                {"adSlotRenderer": {"lockupViewModel": lockup("hidden00001")}},
                {"lockupViewModel": dict(lockup("hidden00002"), contentType="LOCKUP_CONTENT_TYPE_PLAYLIST")},
                {"lockupViewModel": dict(lockup("hidden00003"), contentId="hidden00004")},
                {"lockupViewModel": dict(lockup("hidden00005"), madeForKids=True)},
                {"lockupViewModel": dict(lockup("hidden00006"), availability="private")},
                {"lockupViewModel": dict(lockup("hidden00007"), availability="unlisted")},
                {"lockupViewModel": dict(lockup("hidden00008"), availability="unknown")},
                {"lockupViewModel": dict(lockup("hidden00009"), badges=[{"metadataBadgeRenderer": {
                    "style": "BADGE_STYLE_TYPE_MEMBERS_ONLY"}}])}]
        live = lockup("hidden00011")
        live["contentImage"]["thumbnailViewModel"]["overlays"] = [{"thumbnailOverlayBadgeViewModel": {
            "thumbnailBadges": [{"thumbnailBadgeViewModel": {"badgeStyle": "THUMBNAIL_BADGE_STYLE_LIVE"}}]}}]
        rows.append({"lockupViewModel": live})
        bad_endpoint = lockup("hidden00010")
        bad_endpoint["rendererContext"]["commandContext"]["onTap"]["innertubeCommand"]["watchEndpoint"]["playlistId"] = "PLfixture"
        rows.append({"lockupViewModel": bad_endpoint})
        initial = {"currentVideoEndpoint": {"watchEndpoint": {"videoId": current}}, "contents": {
            "twoColumnWatchNextResults": {"secondaryResults": {"secondaryResults": {"results": [
                {"itemSectionRenderer": {"contents": rows}}, {"continuationItemRenderer": {"token": "must-not-leak"}},
            ]}}}}}
        source = dict(protocol="https", height=360, ext="mp4", vcodec="avc1", acodec="mp4a",
                      url="https://cdn.googlevideo.com/movie")
        raw = dict(id=current, title="Exact public video", availability="public", formats=[source])

        class Sources(_FakePlaylistYoutubeDL, extractor.YoutubeDL):
            def add_info_extractor(self, ie):
                self.watch = ie

            def extract_info(self, url, *, download):
                assert url == "https://www.youtube.com/watch?v=" + current and not download
                self.watch._download_initial_data(current, None, None, None)
                return raw

        with patch("yt_dlp.extractor.youtube.YoutubeIE._download_initial_data", return_value=initial) as load:
            reply = extractor.watch_stream({"id": current}, ydl_factory=Sources)
            load.assert_called_once()
            self.assertEqual([(row["id"], row["isShort"], row["views"]) for row in reply["related"]],
                             [(movie, False, 1234), (short, True, 2000)])
            self.assertEqual(reply["related"][0]["creator"], "Public creator")
            self.assertEqual(reply["related"][0]["channelID"], channel)
            self.assertEqual(reply["related"][0]["duration"], 1066)
            self.assertTrue(reply["related"][0]["publishedAt"].endswith("Z"))
            self.assertEqual(reply["related"][1]["portrait"], "oar1")
            self.assertNotIn("must-not-leak", json.dumps(reply["related"]))
            self.assertNotIn("://", json.dumps(reply["related"]))
            for change in (dict(availability="unlisted"), dict(availability="private"), dict(is_live=True),
                           dict(is_made_for_kids=True), dict(age_limit=18), dict(formats=[]),
                           dict(formats=[dict(source, has_drm=True), source])):
                with patch.dict(raw, change):
                    self.assertNotIn("related", extractor.watch_stream({"id": current}, ydl_factory=Sources))
            with patch.dict(initial, currentVideoEndpoint={"watchEndpoint": {"videoId": movie}}):
                self.assertNotIn("related", extractor.watch_stream({"id": current}, ydl_factory=Sources))
            rows[:] = [{"lockupViewModel": lockup(f"listed{index:05d}")} for index in range(30)]
            rows.append({"reelShelfRenderer": {"items": [clip]}})
            limited = extractor.watch_stream({"id": current, "fullCatalog": True}, ydl_factory=Sources)
            self.assertEqual(len(limited["related"]), 24)
            self.assertEqual(len({row["id"] for row in limited["related"]}), 24)
            self.assertEqual(limited["related"][-1]["id"], short)

    def test_watch_next_compact_labels_and_avatar_byline(self) -> None:
        movie = "MnOpQr456_-"
        channel = "UC" + "A" * 22
        parts = [
            {"text": {"content": "The creator"}},
            {"text": {"content": "2.4M"}, "accessibilityLabel": "2.4 million views"},
            {"text": {"content": "1y ago"}, "accessibilityLabel": "1 year ago"},
        ]
        card = {
            "contentType": "LOCKUP_CONTENT_TYPE_VIDEO", "contentId": movie,
            "rendererContext": {"commandContext": {"onTap": {"innertubeCommand": {
                "watchEndpoint": {"videoId": movie}}}}},
            "metadata": {"lockupMetadataViewModel": {
                "image": {"decoratedAvatarViewModel": {
                    "rendererContext": {"commandContext": {"onTap": {"innertubeCommand": {
                        "browseEndpoint": {"browseId": channel}}}}},
                    "avatar": {"avatarViewModel": {"image": {"sources": [
                        {"url": "https://yt3.ggpht.com/CreatorAvatar=s88"}]}}}}},
                "title": {"content": "Example"},
                "metadata": {"contentMetadataViewModel": {"metadataRows": [{"metadataParts": parts}]}}
            }},
        }

        def read():
            return extractor._watch_related_video("lockupViewModel", card, "AbCdEf123_-")

        row = read()
        self.assertEqual((row["channelID"], row["creator"], row["avatarID"]),
                         (channel, "The creator", "CreatorAvatar"))
        self.assertEqual(row["views"], 2_400_000)
        self.assertTrue(row["publishedAt"].endswith("Z"))
        with patch("yt_dlp.extractor.youtube.YoutubeIE.extract_relative_time", None):
            no_time = read()
        self.assertNotIn("publishedAt", no_time)
        self.assertEqual(no_time["id"], movie)
        parts.pop(0)
        self.assertIsNone(read()["creator"])
        parts[0]["accessibilityLabel"] = "2.4 million subscribers"
        self.assertNotIn("views", read())

    def test_watch_related_respects_its_budget_and_the_stream_envelope(self) -> None:
        related = [{"title": "x" * (24 * 1024)} for _ in range(4)]
        result = {"sources": []}
        extractor._watch_fit_related(result, related)
        self.assertEqual(len(result["related"]), 2)
        self.assertLessEqual(len(json.dumps(result["related"]).encode()), 72 * 1024)
        result = {"sources": [], "summary": {"description": "x" * (325 * 1024)}}
        extractor._watch_fit_related(result, related)
        self.assertEqual(len(result["related"]), 1)
        self.assertLessEqual(len(illucet_bridge._envelope("watch_stream", result).encode()), 352 * 1024)

    def test_watch_counts_from_current_page_are_early_numeric_and_scoped(self) -> None:
        from yt_dlp.extractor.youtube import YoutubeIE
        current = "AbCdEf123_-"
        likes = {"buttonViewModel": {"accessibilityText": "1,234 likes"}}
        for key in ("defaultButtonViewModel", "toggleButtonViewModel", "toggleButtonViewModel",
                    "likeButtonViewModel", "likeButtonViewModel", "segmentedLikeDislikeButtonViewModel"):
            likes = {key: likes}
        header = {"commentCount": {"simpleText": "No comments"}}
        rows = [{"videoPrimaryInfoRenderer": {"videoActions": {"menuRenderer": {"topLevelButtons": [likes]}}}},
                {"itemSectionRenderer": {"contents": [{"commentsEntryPointHeaderRenderer": header}]}}]
        page = {"currentVideoEndpoint": {"watchEndpoint": {"videoId": current}},
                "contents": {"twoColumnWatchNextResults": {"results": {"results": {"contents": rows}}}}}
        events = []
        def receive(kind, **payload):
            events.append((kind, payload))
        read = YoutubeIE()._get_count
        extractor._watch_early_counts(page, "wrongID1234", receive, read)
        extractor._watch_early_counts({}, current, receive, read)
        self.assertEqual(events, [])
        extractor._watch_early_counts(page, current, receive, read)
        self.assertEqual(events, [("watch_counts", dict(id=current, likes=1234, comments=0))])
        rows.clear()
        extractor._watch_early_counts(page, current, receive, read)
        self.assertEqual(len(events), 1)
        page["engagementPanels"] = [{"engagementPanelSectionListRenderer": {
            "panelIdentifier": "comment-item-section", "header": {
                "engagementPanelTitleHeaderRenderer": {"contextualInfo": {"simpleText": "214"}}}}}]
        extractor._watch_early_counts(page, current, receive, read)
        self.assertEqual(events[-1], ("watch_counts", dict(id=current, likes=None, comments=214)))

    def test_watch_video_client_only_registers_the_scoped_video_reader(self) -> None:
        with patch.object(extractor.YoutubeDL, "add_default_info_extractors", side_effect=AssertionError("unused sites")):
            with extractor._watch_video_client(extractor._options(extractor._SafeLogger())) as ydl:
                extractor._watch_artwork(ydl, search=False, reply_links={})
                self.assertEqual(list(ydl._ies), ["Youtube"])
                reader = ydl.get_info_extractor("Youtube")
                self.assertTrue(reader.suitable("https://www.youtube.com/watch?v=AbCdEf123_-"))
                self.assertFalse(reader.suitable("https://example.org/watch?v=AbCdEf123_-"))
                self.assertFalse(ydl.params["nocheckcertificate"])
                self.assertTrue(ydl.params["skip_download"])

    def test_watch_playback_returns_safe_metadata_and_reuses_only_matching_discussion(self) -> None:
        video_id = "AbCdEf123_-"
        class Sources(_FakePlaylistYoutubeDL):
            def extract_info(self, url, *, download):
                return dict(id=video_id, title="Public sample", availability="public",
                            like_count=21, comment_count=135, description="token=must-not-leak",
                            formats=[dict(protocol="https", height=360, ext="mp4", vcodec="avc1", acodec="mp4a",
                                          url="https://cdn.googlevideo.com/movie")])

        def capture(ydl, *, search, discussion, related, emit_event, caption_hints):
            caption_hints.add(video_id)
            discussion.append({"itemSectionRenderer": {"sectionIdentifier": "comment-item-section"}})
            return {}

        with patch.object(extractor, "_watch_artwork", capture):
            start = extractor.watch_stream({"id": video_id}, ydl_factory=Sources)
        self.assertEqual(start["sources"][0]["captionHint"], {"id": video_id, "catalog": "quick"})
        self.assertNotIn("timedtext", json.dumps(start))
        summary = start["summary"]
        self.assertEqual((summary["likes"], summary["commentCount"]), (21, 135))
        self.assertFalse(summary["commentsAvailable"])
        self.assertNotIn("must-not-leak", json.dumps(start))
        self.assertNotIn("googlevideo", json.dumps(summary))
        self.assertFalse(Sources.last_options["getcomments"])
        self.assertEqual(Sources.last_options["extractor_args"]["youtube"]["player_client"], ["visionos"])
        pending = extractor._watch_discussion[video_id]
        other = "MnOpQr456_-"
        with patch.object(extractor, "_watch_artwork", capture):
            cached = Sources.extract_info
            def another(instance, url, *, download):
                return dict(cached(instance, url, download=download), id=other)
            with patch.object(Sources, "extract_info", another):
                other_start = extractor.watch_stream({"id": other}, ydl_factory=Sources)
                self.assertNotIn("captionHint", other_start["sources"][0])
        self.assertIn(other, extractor._watch_discussion)
        self.assertIn(video_id, extractor._watch_discussion)
        from yt_dlp.extractor.youtube import YoutubeIE
        with (patch.object(YoutubeIE, "__init__", return_value=None),
              patch.object(YoutubeIE, "initialize"),
              patch.object(YoutubeIE, "extract_comments") as read):
            read.return_value.return_value = {"comments": [dict(id="one", parent="root", text="Hello")]}
            result = extractor.watch_details({"id": video_id}, ydl_factory=Sources)
            self.assertEqual(result["comments"][0]["text"], "Hello")
            self.assertEqual(result["commentCount"], 135)
            self.assertNotIn(video_id, extractor._watch_discussion)
            self.assertIn(other, extractor._watch_discussion)
            read.assert_called_once()
            for marker, requested in [(pending[0], "MnOpQr456_-"), (0, video_id)]:
                extractor._watch_discussion = {video_id: (marker, summary, pending[2])}
                with patch.object(Sources, "extract_info", side_effect=RuntimeError("new page required")):
                    with self.assertRaisesRegex(RuntimeError, "new page required"):
                        extractor.watch_details({"id": requested}, ydl_factory=Sources)
            read.assert_called_once()

            # A prediction only consumes the matching, recent stream context.
            # Never fall back to a full video extraction in the background.
            prediction = {"id": video_id, "prefetch": True}
            with patch.object(Sources, "extract_info", side_effect=AssertionError("no new page")):
                for extra in ({"expanded": True}, {"sort": "new"}, {"topCount": 10, "replyCount": 1}, {"prefetch": 1}, {}):
                    with self.assertRaises(extractor.SafeExtractionFailure):
                        extractor.watch_details(prediction | extra, ydl_factory=Sources)
                extractor._watch_discussion[video_id] = pending
                self.assertEqual(extractor.watch_details(prediction, ydl_factory=Sources)["comments"][0]["text"], "Hello")
                self.assertLessEqual(Sources.last_options["socket_timeout"], 2)
                for options in ({"firstPage": True}, {"firstPage": True, "sort": "new"}, {"expanded": True},
                                {"topCount": 35, "replyCount": 5}):
                    page = extractor.watch_details({"id": video_id, **options}, ydl_factory=Sources)
                    self.assertEqual(page["comments"][0]["text"], "Hello")
                    self.assertIs(extractor._watch_discussion[video_id], pending)
                read.return_value.return_value = {"comments": []}
                self.assertFalse(extractor.watch_details(prediction, ydl_factory=Sources)["commentsAvailable"])

    def test_watch_top_page_uses_one_real_continuation_only_after_playback(self) -> None:
        from yt_dlp.extractor.youtube import YoutubeIE
        video_id, other = "AbCdEf123_-", "MnOpQr456_-"
        context = [{"itemSectionRenderer": {"sectionIdentifier": "comment-item-section",
                    "continuations": [{"nextContinuationData": {"continuation": "root"}}]}}]
        pending = (extractor.time.monotonic() + 120, {"video": {"id": video_id}}, context)

        def endpoint(token):
            return {"continuationCommand": {"token": token}}

        def page(items):
            return {"onResponseReceivedEndpoints": [{"appendContinuationItemsAction": {"continuationItems": items}}]}

        def batch(numbers, next_token):
            return page([{"commentRenderer": {"commentId": "row" + str(index),
                                              "contentText": {"simpleText": "Example " + str(index)}}}
                         for index in numbers] + [{"continuationItemRenderer": {"continuationEndpoint": endpoint(next_token)}}])

        header = page([{"commentsHeaderRenderer": {"sortMenu": {"sortFilterSubMenuRenderer": {
            "subMenuItems": [{"serviceEndpoint": endpoint("firstBatch")}]}}}}])
        with (patch.object(extractor, "_watch_discussion", {video_id: pending}),
              patch.object(extractor, "_watch_top_links", extractor.OrderedDict()),
              patch.object(YoutubeIE, "initialize"),
              patch.object(YoutubeIE, "_extract_response",
                           side_effect=[header, batch(range(20), "secondBatch"), batch(range(20, 40), "thirdBatch")]) as request,
              patch.object(extractor.YoutubeDL, "urlopen", side_effect=AssertionError("unexpected network")),
              patch.object(extractor.YoutubeDL, "extract_info", side_effect=AssertionError("duplicate page extraction"))):
            first = extractor.watch_details({"id": video_id, "prefetch": True})
            self.assertEqual([row["id"] for row in first["comments"]], ["row" + str(i) for i in range(20)])
            self.assertTrue(first["hasMoreTop"])
            self.assertNotIn("secondBatch", json.dumps(first))
            self.assertEqual(request.call_count, 2)
            follow = {"id": video_id, "afterTop": "row19"}
            for change in ({"id": other}, {"afterTop": "row0"}, {"afterTop": {}}, {"token": "secondBatch"},
                           {"prefetch": True}, {"replyTo": "row19"}, {"sort": "new"}, {"expanded": True}):
                with self.assertRaises(extractor.SafeExtractionFailure):
                    extractor.watch_details(follow | change)
            tail = extractor.watch_details(follow)
            self.assertEqual([row["id"] for row in tail["comments"]], ["row" + str(i) for i in range(20, 32)])
            self.assertNotIn("Batch", json.dumps(tail))
            self.assertEqual([call.kwargs["query"]["continuation"] for call in request.call_args_list],
                             ["root", "firstBatch", "secondBatch"])
            with patch.object(extractor.time, "monotonic", return_value=pending[0] + 30):
                with self.assertRaises(extractor.SafeExtractionFailure):
                    extractor.watch_details(follow)

    def test_watch_first_page_defers_network_replies_and_binds_them_to_one_video(self) -> None:
        from yt_dlp.extractor.youtube import YoutubeIE
        video_id, other, parent = "AbCdEf123_-", "MnOpQr456_-", "publicParent"
        token = "examplePublicContinuation"
        links = {}
        reader = extractor._watch_reader(YoutubeIE, links)()
        root = {"continuations": [{"nextContinuationData": {"continuation": token}}]}
        with patch.object(YoutubeIE, "_extract_response", side_effect=AssertionError("reply fetched too early")):
            self.assertEqual(list(reader._comment_entries(root, {}, video_id, parent, depth=2)), [])
        self.assertEqual(reader.ie_key(), YoutubeIE.ie_key())
        self.assertEqual(links, {(video_id, parent): token})
        summary = {"video": {"id": video_id}}
        with patch.object(extractor, "_watch_reply_links", extractor.OrderedDict()):
            page = extractor._watch_thread_page(summary, [{"id": parent, "text": "First"}], 16, links)
            self.assertTrue(page["comments"][0]["hasReplies"])
            self.assertNotIn(token, json.dumps(page))
            request = {"id": video_id, "replyTo": parent}
            for extra in ({"id": other}, {"replyTo": "another"}, {"replyTo": {}},
                          {"token": token}, {"prefetch": True}, {"sort": "new"}, {"firstPage": True}):
                with self.assertRaises(extractor.SafeExtractionFailure):
                    extractor.watch_details(request | extra, ydl_factory=_FakePlaylistYoutubeDL)
            rows = [{"id": "one", "parent": parent, "text": "Hello"},
                    {"id": "two", "parent": "other", "text": "Wrong"},
                    {"id": "three", "parent": "root", "text": "Unrelated"}]
            with (patch.object(YoutubeIE, "__init__", return_value=None),
                  patch.object(YoutubeIE, "initialize"),
                  patch.object(YoutubeIE, "_comment_entries", return_value=iter(rows)) as read):
                result = extractor.watch_details(request, ydl_factory=_FakePlaylistYoutubeDL)
                read.assert_called_once_with(root, {}, video_id, parent=parent, depth=2)
                self.assertEqual([row["id"] for row in result["comments"]], ["one"])
                self.assertNotIn(token, json.dumps(result))
            extractor._watch_reply_links[(video_id, parent)] = (0, token)
            with self.assertRaises(extractor.SafeExtractionFailure):
                extractor.watch_details(request, ydl_factory=_FakePlaylistYoutubeDL)

    def test_watch_discussion_preserves_reported_totals_and_binds_replies_to_video(self) -> None:
        class Discussion(_FakePlaylistYoutubeDL):
            def extract_info(self, url, *, download, process):
                assert not download and not process
                assert url == "https://www.youtube.com/watch?v=AbCdEf123_-"
                return dict(id="AbCdEf123_-", title="Short film", like_count=20, comment_count=500,
                            description="token=must-not-leak", url="https://signed.invalid/")

            def process_ie_result(self, info, *, download):
                assert not download
                info.update(comment_count=4, comments=[
                    dict(id="one", parent="root", text="First", author="@user", like_count=0,
                         author_thumbnail="https://signed.invalid/"),
                    dict(id="one.reply", parent="one", text="Thanks", author_is_uploader=True),
                    dict(id="one", text="duplicate"),
                    dict(id="orphan", parent="missing", text="Unrelated"),
                ])
                return info

        request = {"action": "watch_details", "id": "AbCdEf123_-"}
        page = extractor.watch_details(request, ydl_factory=Discussion)
        self.assertEqual(page["commentCount"], 500)
        self.assertEqual([c["id"] for c in page["comments"]], ["one", "one.reply"])
        self.assertTrue(page["comments"][1]["creator"])
        self.assertEqual(page["likes"], 20)
        self.assertNotIn("must-not-leak", json.dumps(page))
        self.assertNotIn("signed.invalid", json.dumps(page))
        self.assertNotIn("cookiefile", Discussion.last_options)
        self.assertEqual(Discussion.last_options["extractor_args"]["youtube"]["max_comments"][0], "24")
        self.assertEqual(Discussion.last_options["extractor_args"]["youtube"]["comment_sort"], ["top"])
        extractor.watch_details(request | {"sort": "new"}, ydl_factory=Discussion)
        self.assertEqual(Discussion.last_options["extractor_args"]["youtube"]["comment_sort"], ["new"])
        extractor.watch_details(request | {"topCount": 25, "replyCount": 3}, ydl_factory=Discussion)
        self.assertEqual(Discussion.last_options["extractor_args"]["youtube"]["max_comments"], ["100", "25", "75", "3", "2"])
        extractor.watch_details(request | {"topCount": 35, "replyCount": 5}, ydl_factory=Discussion)
        self.assertEqual(Discussion.last_options["extractor_args"]["youtube"]["max_comments"], ["210", "35", "175", "5", "2"])
        empty = extractor.watch_details(request | {"topCount": 0, "replyCount": 0}, ydl_factory=Discussion)
        self.assertFalse(Discussion.last_options["getcomments"])
        self.assertEqual(empty["comments"], [])
        for invalid in ({"id": "bad"}, {"account_cookies": []}, {"sort": "private"}, {"expanded": 1},
                        {"topCount": 10}, {"topCount": 101, "replyCount": 3}, {"topCount": 25, "replyCount": True},
                        {"topCount": 35, "replyCount": 6}, {"topCount": 35.0, "replyCount": 5},
                        {"sort": "new", "topCount": 25, "replyCount": 3}):
            with self.assertRaises(extractor.SafeExtractionFailure):
                extractor.watch_details(request | invalid, ydl_factory=Discussion)

        class Mismatch(Discussion):
            def process_ie_result(self, info, *, download):
                return {"id": "MnOpQr456_-", "comments": []}
        with self.assertRaises(extractor.SafeExtractionFailure):
            extractor.watch_details(request, ydl_factory=Mismatch)

    def test_playlist_action_is_bounded_flat_and_secret_free(self) -> None:
        result = extractor.extract_playlist(
            {
                "action": "extract_playlist",
                "url": (
                    "https://www.youtube.com/shorts/AbCdEf123_-?"
                    "list=PLFixture_123&si=tracking-secret"
                ),
                "maximum_entries": 25,
                "download": False,
            },
            ydl_factory=_FakePlaylistYoutubeDL,
        )

        self.assertEqual(
            _FakePlaylistYoutubeDL.last_url,
            (
                "https://www.youtube.com/watch?"
                "v=AbCdEf123_-&list=PLFixture_123"
            ),
        )
        self.assertEqual(result["playlist_id"], "PLFixture_123")
        self.assertEqual(result["kind"], "shorts")
        self.assertEqual(result["referenced_video_id"], "AbCdEf123_-")
        self.assertEqual(result["reported_item_count"], 4)
        self.assertEqual(result["estimated_total_bytes"], 4_000)
        self.assertEqual(len(result["entries"]), 4)
        self.assertEqual(result["entries"][0]["availability"], "available")
        self.assertEqual(result["entries"][1]["availability"], "privateVideo")
        self.assertEqual(result["entries"][2]["availability"], "unavailable")
        self.assertIsNone(result["entries"][1]["canonical_url"])
        self.assertEqual(
            result["entries"][3]["canonical_url"],
            "https://www.youtube.com/watch?v=MnOpQr456_-",
        )
        self.assertFalse(result["is_truncated"])

        options = _FakePlaylistYoutubeDL.last_options
        assert options is not None
        self.assertIs(options["skip_download"], True)
        self.assertIs(options["simulate"], True)
        self.assertIs(options["noplaylist"], False)
        self.assertIs(options["extract_flat"], True)
        self.assertIs(options["ignoreerrors"], True)
        self.assertIs(options["ignore_no_formats_error"], True)
        self.assertEqual(options["playlistend"], 26)
        self.assertEqual(options["allowed_extractors"], ["youtube", "youtube:tab", "youtube:playlist"])
        self.assertEqual(options["js_runtimes"], {})
        self.assertEqual(options["remote_components"], set())

        encoded = json.dumps(result, sort_keys=True)
        self.assertNotIn("must-not-leak", encoded)
        self.assertNotIn("tracking-secret", encoded)
        self.assertNotIn("signed.invalid", encoded)
        self.assertNotIn("formats", encoded)

    def test_playlist_url_classification_and_limits(self) -> None:
        cases = (
            (
                "https://youtube.com/playlist?list=PLFixture_123",
                "playlist",
                None,
            ),
            (
                "https://youtube.com/watch?v=AbCdEf123_-&list=RDMM123",
                "mix",
                "AbCdEf123_-",
            ),
            (
                "https://youtube.com/playlist?list=WL",
                "privateCollection",
                None,
            ),
        )
        for url, kind, video_id in cases:
            with self.subTest(url=url):
                intent = extractor._normalize_youtube_playlist_url(url)
                self.assertEqual(intent.kind, kind)
                self.assertEqual(intent.referenced_video_id, video_id)
                self.assertNotIn("v=", intent.canonical_url)

        invalid_cases = (
            "https://youtube.com/playlist",
            "https://youtube.com/channel/UC123?list=PLFixture_123",
            "https://example.com/playlist?list=PLFixture_123",
        )
        for url in invalid_cases:
            with self.subTest(url=url):
                with self.assertRaises(
                    extractor.SafeExtractionFailure
                ):
                    extractor._normalize_youtube_playlist_url(url)

        for limit in (0, 501, True, 2.5):
            with self.subTest(limit=limit):
                with self.assertRaises(
                    extractor.SafeExtractionFailure
                ) as context:
                    extractor.extract_playlist(
                        {
                            "url": (
                                "https://youtube.com/playlist?"
                                "list=PLFixture_123"
                            ),
                            "maximum_entries": limit,
                            "download": False,
                        },
                        ydl_factory=_FakePlaylistYoutubeDL,
                    )
                self.assertEqual(
                    context.exception.code,
                    "invalid_playlist_limit",
                )

    def test_playlist_action_never_silently_exceeds_entry_limit(self) -> None:
        result = extractor.extract_playlist(
            {
                "url": (
                    "https://youtube.com/playlist?"
                    "list=PLFixture_123"
                ),
                "maximum_entries": 2,
                "download": False,
            },
            ydl_factory=_FakePlaylistYoutubeDL,
        )

        self.assertEqual(len(result["entries"]), 2)
        self.assertTrue(result["is_truncated"])

    def test_complete_sensitive_values_are_redacted_from_text(self) -> None:
        source = (
            "Ordinary metadata stays useful.\n"
            "Authorization: Bearer supersecret\n"
            "Cookie: session=abc; other=def\n"
            'token="two words" visible-tail\n'
            "source=https://example.invalid/watch?"
            "token=query-secret&quality=1080p&n=n-secret\n"
            "The words token bucket and Cookie Monster stay visible."
        )

        redacted = extractor._redact_text(source, maximum=4_096)

        assert redacted is not None
        for secret in (
            "supersecret",
            "session=abc",
            "other=def",
            "two words",
            "query-secret",
            "n-secret",
        ):
            with self.subTest(secret=secret):
                self.assertNotIn(secret, redacted)
        self.assertIn("Authorization: [REDACTED]", redacted)
        self.assertIn("Cookie: [REDACTED]", redacted)
        self.assertIn('token=[REDACTED] visible-tail', redacted)
        self.assertIn("quality=1080p", redacted)
        self.assertIn("Ordinary metadata stays useful.", redacted)
        self.assertIn("token bucket", redacted)
        self.assertIn("Cookie Monster", redacted)

    def test_url_validation_rejects_non_media_and_other_hosts(self) -> None:
        cases = (
            ("https://www.youtube.com/", "url_does_not_identify_media"),
            (
                "https://www.youtube.com/playlist?list=fixture",
                "playlist_confirmation_required",
            ),
            ("https://example.com/watch?v=dQw4w9WgXcQ", "unsupported_site"),
            (
                "file:///private/etc/passwd",
                "invalid_url",
            ),
        )
        for url, expected_code in cases:
            with self.subTest(url=url):
                with self.assertRaises(
                    extractor.SafeExtractionFailure
                ) as context:
                    extractor.extract_metadata(
                        {"url": url, "download": False},
                        ydl_factory=_FakeYoutubeDL,
                    )
                self.assertEqual(context.exception.code, expected_code)

    def test_action_cannot_enable_downloads(self) -> None:
        with self.assertRaises(
            extractor.SafeExtractionFailure
        ) as context:
            extractor.extract_metadata(
                {
                    "url": "https://youtu.be/dQw4w9WgXcQ",
                    "download": True,
                },
                ydl_factory=_FakeYoutubeDL,
            )
        self.assertEqual(context.exception.code, "downloads_disabled")

    def test_bridge_returns_a_bounded_typed_error(self) -> None:
        response = json.loads(
            illucet_bridge.handle_request(
                json.dumps(
                    {
                        "action": "extract_metadata",
                        "url": "https://example.com/not-media",
                        "download": False,
                    }
                )
            )
        )
        self.assertIs(response["ok"], False)
        self.assertEqual(response["action"], "extract_metadata")
        self.assertEqual(response["error"]["code"], "unsupported_site")
        self.assertNotIn("traceback", json.dumps(response).lower())

    def test_provider_failure_exposes_only_a_fixed_diagnostic_code(self) -> None:
        failure = provider.IllucetProviderFailure(
            "https://signed.invalid/?token=must-not-leak",
            reason="runtime_reference_error",
        )
        classified = extractor.classify_extraction_error(failure)

        self.assertEqual(
            classified.code,
            "javascript_challenge_failure.runtime_reference_error",
        )
        self.assertNotIn("signed.invalid", classified.message)
        self.assertNotIn("must-not-leak", classified.message)

    def test_runtime_failure_classification_drops_thrown_text(self) -> None:
        reason = provider._classify_runtime_failure(
            RuntimeError(
                "QuickJS safe thrown text: super secret password"
            )
        )

        self.assertEqual(reason, "runtime_error")
        self.assertNotIn("super secret password", reason)


class RecentExtractionTests(unittest.TestCase):
    url = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"

    class Factory(_FakeYoutubeDL):
        calls = 0
        fail = False

        def extract_info(self, url, *, download):
            type(self).calls += 1
            if type(self).fail:
                raise RuntimeError("fixture extraction failed")
            info = (super().extract_info(RecentExtractionTests.url, download=download)
                    if provider._active_extraction_diagnostics.get() is not None else {})
            info["id"] = url.rsplit("=", 1)[-1]
            raw = _FakeStreamYoutubeDL({}).extract_info(RecentExtractionTests.url, download=False)["formats"][0]
            raw["http_headers"] = {"User-Agent": "Illucet fixture"}
            raw["url"] += "&generation=" + str(type(self).calls)
            info["formats"] = [raw]
            return info

    def setUp(self):
        extractor.clear_recent_extractions()
        self.Factory.calls = 0
        self.Factory.fail = False

    def tearDown(self):
        extractor.clear_recent_extractions()

    def analyze(self, **options):
        return extractor.extract_metadata({"url": self.url, "retain_for_download": True, **options},
                                          ydl_factory=self.Factory)

    def resolve(self, **options):
        return extractor.resolve_streams({"url": self.url, "format_ids": ["251"], **options},
                                         ydl_factory=self.Factory)

    def test_immediate_analysis_and_resolution_use_one_extraction(self):
        initial = self.analyze()
        prepared = self.analyze(reuse_recent_extraction=True)
        self.assertEqual(initial, prepared)
        self.assertNotIn("transport-secret", json.dumps(prepared))
        resolved = self.resolve(reuse_token=prepared["reuse_token"])
        self.assertEqual(self.Factory.calls, 1)
        self.assertEqual(resolved["streams"][0]["expected_bytes"], 12345)
        self.assertEqual(resolved["streams"][0]["http_headers"], {"User-Agent": "Illucet fixture"})
        self.assertIn("generation=1", resolved["streams"][0]["url"])
        self.assertFalse(extractor._recent_extractions)
        self.resolve(reuse_token=prepared["reuse_token"])
        self.assertEqual(self.Factory.calls, 2)  # Single use, including a replayed token.

    def test_cached_handoff_preserves_original_not_before_time(self):
        from unittest.mock import patch
        original = self.Factory.extract_info
        deadline = 1_800_000_004
        def with_deadline(factory, *args, **kwargs):
            info = original(factory, *args, **kwargs)
            info["formats"][0]["available_at"] = deadline
            return info
        with patch.object(self.Factory, "extract_info", with_deadline):
            with patch.object(extractor.time, "time", return_value=deadline - 4):
                prepared = self.analyze()
            with patch.object(extractor.time, "time", return_value=deadline - 2):
                resolved = self.resolve(reuse_token=prepared["reuse_token"])
        self.assertEqual(self.Factory.calls, 1)
        self.assertEqual(resolved["streams"][0]["available_at"], deadline)
        self.assertNotIn("available_at", json.dumps(prepared))

    def test_expiry_is_not_extended_by_reading_and_refreshes_once(self):
        from unittest.mock import patch
        with patch.object(extractor.time, "monotonic", return_value=100):
            first = self.analyze()
        with patch.object(extractor.time, "monotonic", return_value=150):
            self.analyze(reuse_recent_extraction=True)
        with patch.object(extractor.time, "monotonic", return_value=161):
            fresh = self.analyze(reuse_recent_extraction=True)
            self.resolve(reuse_token=fresh["reuse_token"])
        self.assertNotEqual(first["reuse_token"], fresh["reuse_token"])
        self.assertEqual(self.Factory.calls, 2)

    def test_retry_resolution_without_token_always_refreshes(self):
        first = self.analyze()
        resolved = self.resolve()
        self.assertEqual(self.Factory.calls, 2)
        self.assertIn("generation=2", resolved["streams"][0]["url"])
        self.assertFalse(extractor._recent_extractions)
        self.resolve(reuse_token=first["reuse_token"])
        self.assertEqual(self.Factory.calls, 3)

    def test_wrong_token_and_different_video_cannot_reuse(self):
        first = self.analyze()
        self.resolve(reuse_token="wrong-token")
        self.assertEqual(self.Factory.calls, 2)
        first = self.analyze()
        resolved = self.resolve(url="https://www.youtube.com/watch?v=AbCdEf123_-", reuse_token=first["reuse_token"])
        self.assertEqual(resolved["video_id"], "AbCdEf123_-")
        self.assertEqual(self.Factory.calls, 4)

    def test_explicit_refresh_failure_invalidates_old_result(self):
        self.analyze()
        self.Factory.fail = True
        with self.assertRaises(RuntimeError):
            self.analyze()
        self.assertFalse(extractor._recent_extractions)

    def test_authenticated_requests_bypass_and_clear_anonymous_handoff(self):
        from unittest.mock import patch
        first = self.analyze()
        with patch.object(extractor.illucet_accounts, "downloader", side_effect=lambda request, factory, options: factory(options)):
            fresh = self.analyze(account_cookies=[], reuse_recent_extraction=True)
            self.resolve(account_cookies=[], reuse_token=first["reuse_token"])
        self.assertNotIn("reuse_token", fresh)
        self.assertEqual(self.Factory.calls, 3)
        self.assertFalse(extractor._recent_extractions)

    def test_cancellation_prevents_reuse_and_memory_is_bounded(self):
        from unittest.mock import patch
        self.analyze()
        with patch.object(extractor._illucet_native, "is_cancelled", return_value=True):
            with self.assertRaises(provider.IllucetProviderCancelled):
                self.analyze(reuse_recent_extraction=True)
        self.assertEqual(self.Factory.calls, 1)
        for video in ["AbCdEf123_" + str(i) for i in range(6)]:
            self.analyze(url="https://www.youtube.com/watch?v=" + video)
        self.assertEqual(len(extractor._recent_extractions), 4)
        self.assertNotIn(self.url, extractor._recent_extractions)
        with patch.object(extractor, "_RECENT_MAX_BYTES", 1):
            self.assertNotIn("reuse_token", self.analyze())

    def test_missing_selected_format_refreshes_instead_of_substituting(self):
        first = self.analyze()
        with self.assertRaises(extractor.SafeExtractionFailure):
            self.resolve(format_ids=["not-available"], reuse_token=first["reuse_token"])
        self.assertEqual(self.Factory.calls, 2)
        self.assertFalse(extractor._recent_extractions)

    def test_credentials_and_drm_are_not_retained(self):
        for extra in [{"http_headers": {"Cookie": "secret"}}, {"has_drm": True}]:
            with self.subTest(extra=extra):
                info = {"id": "dQw4w9WgXcQ", "formats": [{"format_id": "251", "protocol": "https",
                    "url": "https://rr1.googlevideo.com/media", **extra}]}
                result = {}
                extractor._remember_extraction(self.url, {"retain_for_download": True}, info, result)
                self.assertNotIn("reuse_token", result)
                self.assertFalse(extractor._recent_extractions)


if __name__ == "__main__":
    unittest.main()
