"""Secret-free metadata extraction through yt-dlp's in-process Python API."""

from __future__ import annotations

import illucet_accounts

import hashlib
import ipaddress
import itertools
import json
import math
import os
import re
import threading
import time
import uuid
from collections import OrderedDict
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any
from urllib.parse import parse_qs, urljoin, urlsplit, urlunsplit
from urllib.error import HTTPError as UrllibHTTPError

import _illucet_native
import certifi
from yt_dlp import YoutubeDL, dependencies as ytdlp_dependencies
from yt_dlp.networking.exceptions import HTTPError as YTDLPHTTPError
from yt_dlp.utils import (
    DownloadError,
    ExtractorError,
    GeoRestrictedError,
    UnsupportedError,
    parse_count,
    parse_duration,
    traverse_obj,
)

import illucet_ytdlp_provider

_MAX_URL_LENGTH = 4_096
_MAX_OUTPUT_BYTES = 8 * 1024 * 1024
_MAX_DESCRIPTION_CHARACTERS = 100_000
_MAX_FORMATS = 2_000
_MAX_THUMBNAILS = 100
_MAX_CHAPTERS = 10_000
_MAX_SUBTITLE_LANGUAGES = 1_000
_MAX_SUBTITLE_FORMATS = 1_000
_MAX_PLAYLIST_ENTRIES = 500
_MAX_HTTP_CHUNK_SIZE_BYTES = 256 * 1024 * 1024
_MAX_STREAM_AVAILABILITY_WAIT_SECONDS = 600
_MAX_DASH_FRAGMENTS = 2_048
_MAX_HLS_PLAN_OUTPUT_BYTES = 128 * 1024
_WATCH_RELATED_MAX = 24
_WATCH_RELATED_BYTES = 72 * 1024
_WATCH_STREAM_RESPONSE_BYTES = 352 * 1024

# Worker-thread-only, anonymous extraction handoff. Serialized bytes bound memory
# and prevent callers mutating shared results. No files, credentials or URL logs.
_RECENT_TTL_SECONDS = 60
_RECENT_MAX_BYTES = 16 * 1024 * 1024
_RECENT_MAX_ENTRIES = 4
_recent_extractions: OrderedDict[str, tuple[float, str, bytes]] = OrderedDict()


def clear_recent_extractions() -> None:
    _recent_extractions.clear()


def _recent_key(url: str) -> str:
    preferences = illucet_ytdlp_provider.active_engine_preferences.get()
    return url if not preferences else url + "#" + hashlib.sha256(json.dumps(preferences, sort_keys=True).encode()).hexdigest()


def _recent_entry(url: str, request: dict[str, Any]):
    if "account_cookies" in request:
        clear_recent_extractions()
        return None
    now = time.monotonic()
    for key, (deadline, _, _) in list(_recent_extractions.items()):
        if now >= deadline:
            del _recent_extractions[key]
    return _recent_extractions.get(_recent_key(url))


def _remember_extraction(url: str, request: dict[str, Any], info, result) -> None:
    if request.get("retain_for_download") is not True or "account_cookies" in request:
        return
    # Only direct media gets the transport handoff. Manifests retain their fresh
    # resolution/resource validation path. Never retain DRM or account transport.
    formats = []
    keys = ("format_id", "url", "ext", "protocol", "vcodec", "acodec",
            "filesize", "filesize_approx", "downloader_options", "available_at")
    for raw in info.get("formats", [])[:_MAX_FORMATS]:
        if not isinstance(raw, dict) or raw.get("protocol") not in {"http", "https"} or raw.get("has_drm"):
            continue
        try:
            illucet_accounts.validate_media_transport(raw)
            item = {key: raw[key] for key in keys if key in raw}
            item["url"] = _resolved_media_url(raw.get("url"))
            item["http_headers"] = _resolved_headers(raw.get("http_headers"))
            # Keep only the bounded, supported downloader hint.
            item["downloader_options"] = {"http_chunk_size": _http_chunk_size_hint(raw.get("downloader_options"))}
            formats.append(item)
        except SafeExtractionFailure:
            continue
    if not formats:
        return
    token = uuid.uuid4().hex
    encoded = json.dumps({"extraction": result, "info": {"id": info.get("id"), "formats": formats}},
                         separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    if len(encoded) > min(_MAX_OUTPUT_BYTES, _RECENT_MAX_BYTES):
        return
    _recent_entry(url, request)
    _recent_extractions.pop(_recent_key(url), None)
    while _recent_extractions and (len(_recent_extractions) >= _RECENT_MAX_ENTRIES
            or sum(len(entry[2]) for entry in _recent_extractions.values()) + len(encoded) > _RECENT_MAX_BYTES):
        _recent_extractions.popitem(last=False)
    _recent_extractions[_recent_key(url)] = (time.monotonic() + _RECENT_TTL_SECONDS, token, encoded)
    result["reuse_token"] = token
_VIDEO_ID = re.compile(r"^[0-9A-Za-z_-]{11}$")
_PLAYLIST_ID = re.compile(r"^[0-9A-Za-z_-]{2,128}$")
_SAFE_UPLOAD_DATE = re.compile(r"^[0-9]{8}$")
_SENSITIVE_FIELD_PATTERN = (
    r"(?:"
    r"authorization|proxy[-_]?authorization|"
    r"cookie|set[-_]?cookie|"
    r"x[-_]?api[-_]?key|x[-_]?auth[-_]?token|"
    r"api[-_]?key|client[-_]?secret|password|passwd|"
    r"oauth(?:[-_]?token)?|"
    r"access[-_]?token|refresh[-_]?token|id[-_]?token|"
    r"po[-_]?token|token|signature|lsig|nsig|sig"
    r")"
)
_SENSITIVE_HEADER_PATTERN = (
    r"(?:"
    r"authorization|proxy[-_]?authorization|"
    r"cookie|set[-_]?cookie|"
    r"x[-_]?api[-_]?key|x[-_]?auth[-_]?token"
    r")"
)
_SENSITIVE_QUERY_FIELD_PATTERN = (
    r"(?:"
    r"authorization|cookie|"
    r"api[-_]?key|client[-_]?secret|"
    r"oauth(?:[-_]?token)?|"
    r"access[-_]?token|refresh[-_]?token|id[-_]?token|"
    r"po[-_]?token|token|signature|lsig|nsig|sig|n"
    r")"
)
_SENSITIVE_VALUE_PATTERN = (
    r"(?:"
    r'"(?:\\[^\r\n]|[^"\\\r\n])*(?:"|(?=\r?$))|'
    r"'(?:\\[^\r\n]|[^'\\\r\n])*(?:'|(?=\r?$))|"
    r"(?:(?:bearer|basic)\b[^\r\n]*)|"
    r"[^\s&;,}\]\"']+"
    r")"
)
_SECRET_ASSIGNMENT = re.compile(
    (
        r"(?P<prefix>"
        r"(?<![?&#\w-])"
        r"[\"']?"
        + _SENSITIVE_FIELD_PATTERN
        + r"[\"']?\s*[:=]\s*"
        r")"
        + _SENSITIVE_VALUE_PATTERN
    ),
    re.IGNORECASE | re.MULTILINE,
)
_SECRET_HEADER = re.compile(
    (
        r"(?P<prefix>"
        r"(?<![?&#\w-])"
        + _SENSITIVE_HEADER_PATTERN
        + r"\s*:\s*"
        r")[^\r\n]*"
    ),
    re.IGNORECASE | re.MULTILINE,
)
_SECRET_WHOLE_LINE_ASSIGNMENT = re.compile(
    (
        r"(?P<prefix>"
        r"(?<![?&#\w-])"
        + _SENSITIVE_HEADER_PATTERN
        + r"\s*=\s*"
        r")[^\r\n]*"
    ),
    re.IGNORECASE | re.MULTILINE,
)
_SECRET_QUERY_VALUE = re.compile(
    (
        r"(?P<prefix>"
        r"(?:[?&#]|&amp;)"
        + _SENSITIVE_QUERY_FIELD_PATTERN
        + r"="
        r")"
        + _SENSITIVE_VALUE_PATTERN
    ),
    re.IGNORECASE | re.MULTILINE,
)
_YOUTUBE_HOSTS = frozenset(
    {
        "youtube.com",
        "www.youtube.com",
        "m.youtube.com",
        "music.youtube.com",
        "youtu.be",
        "www.youtu.be",
        "youtube-nocookie.com",
        "www.youtube-nocookie.com",
    }
)
_YOUTUBE_THUMBNAIL_HOST_SUFFIXES = (
    ".ytimg.com",
    ".ggpht.com",
)
_MEDIA_HOST_SUFFIXES = (
    ".googlevideo.com",
)
_ALLOWED_STREAM_HEADERS = frozenset(
    {
        "accept",
        "accept-language",
        "origin",
        "referer",
        "user-agent",
        "sec-fetch-mode",
    }
)


@dataclass(frozen=True)
class SafeExtractionFailure(Exception):
    """A bounded error intended to cross the native JSON boundary."""

    code: str
    message: str
    retryable: bool = False

    def __str__(self) -> str:
        return self.message


@dataclass(frozen=True)
class _PlaylistURLIntent:
    extraction_url: str
    canonical_url: str
    playlist_id: str
    kind: str
    referenced_video_id: str | None
    input_was_shorts: bool


class _SafeLogger:
    """Counts yt-dlp diagnostics but deliberately stores no message text."""

    def __init__(self, *, capture_access_failure: bool = False) -> None:
        self.warning_count = 0
        self.error_count = 0
        self.capture_access_failure = capture_access_failure
        self.access_failure = None

    @staticmethod
    def _checkpoint() -> None:
        if _illucet_native.is_cancelled():
            raise illucet_ytdlp_provider.IllucetProviderCancelled(
                "Illucet metadata extraction was cancelled."
            )

    def debug(self, message: object) -> None:
        del message
        self._checkpoint()

    def info(self, message: object) -> None:
        del message
        self._checkpoint()

    def warning(self, message: object) -> None:
        del message
        self.warning_count += 1
        self._checkpoint()

    def error(self, message: object) -> None:
        self.error_count += 1
        self._checkpoint()
        if self.capture_access_failure and isinstance(message, str):
            failure = classify_extraction_error(RuntimeError(message[:8192]))
            if failure.code in {"private_media", "login_required", "age_restriction", "membership_required", "service_challenge"}:
                self.access_failure = failure


def _checkpoint() -> None:
    if _illucet_native.is_cancelled():
        raise illucet_ytdlp_provider.IllucetProviderCancelled(
            "Illucet metadata extraction was cancelled."
        )


def _bounded_text(
    value: object,
    *,
    maximum: int,
    required: bool = False,
) -> str | None:
    if not isinstance(value, str):
        if required:
            raise SafeExtractionFailure(
                "invalid_metadata",
                "The extractor returned incomplete metadata.",
            )
        return None
    value = value.replace("\x00", "\N{REPLACEMENT CHARACTER}").strip()
    if not value:
        if required:
            raise SafeExtractionFailure(
                "invalid_metadata",
                "The extractor returned incomplete metadata.",
            )
        return None
    if len(value.encode("utf-8")) > maximum:
        raise SafeExtractionFailure(
            "metadata_too_large",
            "The extracted metadata exceeds Illucet's safety limit.",
        )
    return value


def _redact_text(value: object, *, maximum: int) -> str | None:
    text = _bounded_text(value, maximum=maximum)
    if text is None:
        return None
    text = _SECRET_ASSIGNMENT.sub(
        lambda match: f"{match.group('prefix')}[REDACTED]",
        text,
    )
    text = _SECRET_HEADER.sub(
        lambda match: f"{match.group('prefix')}[REDACTED]",
        text,
    )
    text = _SECRET_WHOLE_LINE_ASSIGNMENT.sub(
        lambda match: f"{match.group('prefix')}[REDACTED]",
        text,
    )
    return _SECRET_QUERY_VALUE.sub(
        lambda match: f"{match.group('prefix')}[REDACTED]",
        text,
    )


def _normalize_youtube_url(value: object) -> str:
    raw_url = _bounded_text(
        value,
        maximum=_MAX_URL_LENGTH,
        required=True,
    )
    assert raw_url is not None
    try:
        parsed = urlsplit(raw_url)
        port = parsed.port
    except (TypeError, ValueError):
        raise SafeExtractionFailure(
            "invalid_url",
            "Enter a valid YouTube media URL.",
        ) from None

    host = (parsed.hostname or "").rstrip(".").lower()
    if (
        parsed.scheme.lower() != "https"
        or not host
        or parsed.username is not None
        or parsed.password is not None
        or port not in {None, 80, 443}
    ):
        raise SafeExtractionFailure(
            "invalid_url",
            "Enter a valid HTTPS YouTube media URL.",
        )
    if host not in _YOUTUBE_HOSTS:
        raise SafeExtractionFailure(
            "unsupported_site",
            "This Stage 0 extractor supports YouTube URLs only.",
        )

    path_parts = [part for part in parsed.path.split("/") if part]
    video_id: str | None = None
    route = "watch"
    if host in {"youtu.be", "www.youtu.be"}:
        if path_parts:
            video_id = path_parts[0]
    elif parsed.path.rstrip("/") == "/watch":
        try:
            video_id = parse_qs(
                parsed.query,
                keep_blank_values=False,
                max_num_fields=64,
            ).get("v", [None])[0]
        except ValueError:
            raise SafeExtractionFailure(
                "invalid_url",
                "The YouTube URL contains too many parameters.",
            ) from None
    elif len(path_parts) >= 2 and path_parts[0] in {
        "embed",
        "live",
        "shorts",
        "v",
    }:
        route = path_parts[0]
        video_id = path_parts[1]
    elif path_parts and path_parts[0] in {"playlist", "channel", "user"}:
        raise SafeExtractionFailure(
            "playlist_confirmation_required",
            "Choose a specific video before running this Stage 0 test.",
        )

    if not isinstance(video_id, str) or not _VIDEO_ID.fullmatch(video_id):
        raise SafeExtractionFailure(
            "url_does_not_identify_media",
            "The URL does not identify a supported YouTube video.",
        )

    if route in {"shorts", "live"}:
        return f"https://www.youtube.com/{route}/{video_id}"
    return f"https://www.youtube.com/watch?v={video_id}"


def _normalize_youtube_playlist_url(value: object) -> _PlaylistURLIntent:
    raw_url = _bounded_text(
        value,
        maximum=_MAX_URL_LENGTH,
        required=True,
    )
    assert raw_url is not None
    try:
        parsed = urlsplit(raw_url)
        port = parsed.port
        query = parse_qs(
            parsed.query,
            keep_blank_values=False,
            max_num_fields=64,
        )
    except (TypeError, ValueError):
        raise SafeExtractionFailure(
            "invalid_url",
            "Enter a valid YouTube playlist URL.",
        ) from None

    host = (parsed.hostname or "").rstrip(".").lower()
    if (
        parsed.scheme.lower() != "https"
        or not host
        or parsed.username is not None
        or parsed.password is not None
        or port not in {None, 80, 443}
    ):
        raise SafeExtractionFailure(
            "invalid_url",
            "Enter a valid HTTPS YouTube playlist URL.",
        )
    if host not in _YOUTUBE_HOSTS:
        raise SafeExtractionFailure(
            "unsupported_site",
            "Playlist analysis currently supports YouTube URLs only.",
        )

    parts = [part for part in parsed.path.split("/") if part]
    if "list" not in query and host not in {"youtu.be", "www.youtu.be"} and parts and (
        parts[0].startswith("@") or parts[0] in {"channel", "c", "user"}
    ):
        base_count = 1 if parts[0].startswith("@") else 2
        if len(parts) in {base_count, base_count + 1} and all(
            re.fullmatch(r"[A-Za-z0-9_@.\-]{1,128}", p) for p in parts[:base_count]
        ):
            tab = parts[base_count] if len(parts) > base_count else "videos"
            kinds = {"videos": "creatorUploads", "shorts": "creatorShorts", "streams": "creatorReplays"}
            if tab in kinds:
                path = "/".join(parts[:base_count]) + "/" + tab
                canonical = "https://www.youtube.com/" + path
                return _PlaylistURLIntent(extraction_url=canonical, canonical_url=canonical,
                    playlist_id=path, kind=kinds[tab], referenced_video_id=None,
                    input_was_shorts=tab == "shorts")

    playlist_id = query.get("list", [None])[0]
    if (
        not isinstance(playlist_id, str)
        or not _PLAYLIST_ID.fullmatch(playlist_id)
    ):
        raise SafeExtractionFailure(
            "url_does_not_identify_playlist",
            "The URL does not identify a supported YouTube playlist.",
        )

    path_parts = [part for part in parsed.path.split("/") if part]
    referenced_video_id: str | None = None
    input_was_shorts = False
    if host in {"youtu.be", "www.youtu.be"}:
        if path_parts:
            referenced_video_id = path_parts[0]
    elif parsed.path.rstrip("/") == "/watch":
        referenced_video_id = query.get("v", [None])[0]
    elif len(path_parts) >= 2 and path_parts[0] in {
        "embed",
        "live",
        "shorts",
        "v",
    }:
        input_was_shorts = path_parts[0] == "shorts"
        referenced_video_id = path_parts[1]
    elif parsed.path.rstrip("/") != "/playlist":
        raise SafeExtractionFailure(
            "url_does_not_identify_playlist",
            "The URL does not identify a supported YouTube playlist.",
        )

    if not isinstance(referenced_video_id, str) or not _VIDEO_ID.fullmatch(
        referenced_video_id
    ):
        referenced_video_id = None

    if playlist_id in {"WL", "LL"}:
        kind = "privateCollection"
    elif playlist_id.startswith("RD"):
        kind = "mix"
    elif input_was_shorts:
        kind = "shorts"
    else:
        kind = "playlist"

    canonical_url = (
        f"https://www.youtube.com/playlist?list={playlist_id}"
    )
    extraction_url = canonical_url
    if referenced_video_id is not None:
        extraction_url = (
            "https://www.youtube.com/watch?"
            f"v={referenced_video_id}&list={playlist_id}"
        )
    return _PlaylistURLIntent(
        extraction_url=extraction_url,
        canonical_url=canonical_url,
        playlist_id=playlist_id,
        kind=kind,
        referenced_video_id=referenced_video_id,
        input_was_shorts=input_was_shorts,
    )


def _safe_thumbnail_url(value: object) -> str | None:
    raw_url = _bounded_text(value, maximum=_MAX_URL_LENGTH)
    if raw_url is None:
        return None
    try:
        parsed = urlsplit(raw_url)
        port = parsed.port
    except (TypeError, ValueError):
        return None
    host = (parsed.hostname or "").rstrip(".").lower()
    if (
        parsed.scheme.lower() != "https"
        or not host
        or parsed.username is not None
        or parsed.password is not None
        or port not in {None, 80, 443}
        or not any(
            host.endswith(suffix)
            for suffix in _YOUTUBE_THUMBNAIL_HOST_SUFFIXES
        )
    ):
        return None
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        address = None
    if (
        host == "localhost"
        or host.endswith(".localhost")
        or (
            address is not None
            and (
                address.is_private
                or address.is_loopback
                or address.is_link_local
                or address.is_reserved
                or address.is_unspecified
            )
        )
    ):
        return None
    return urlunsplit(("https", host, parsed.path, "", ""))


def _safe_subtitle_text(value: object, *, maximum: int) -> str | None:
    if not isinstance(value, str):
        return None
    value = value.replace("\x00", "\N{REPLACEMENT CHARACTER}").strip()
    if not value or len(value.encode("utf-8")) > maximum:
        return None
    return _redact_text(value, maximum=maximum)


def _safe_subtitle_url(value: object) -> str | None:
    if not isinstance(value, str) or value != value.strip():
        return None
    if (
        not value
        or len(value.encode("utf-8")) > _MAX_URL_LENGTH
        or "\\" in value
        or any(character.isspace() or ord(character) < 0x20 for character in value)
    ):
        return None
    try:
        parsed = urlsplit(value)
        port = parsed.port
        host = parsed.hostname
    except (TypeError, ValueError):
        return None
    if (
        parsed.scheme.lower() != "https"
        or not host
        or parsed.username is not None
        or parsed.password is not None
        or port == 0
    ):
        return None
    return value


def _subtitle_identity(prefix: str, *components: object) -> str:
    canonical = json.dumps(
        components,
        ensure_ascii=False,
        separators=(",", ":"),
    ).encode("utf-8")
    return f"{prefix}-{hashlib.sha256(canonical).hexdigest()[:24]}"


def _finite_number(
    value: object,
    *,
    integral: bool = False,
) -> float | int | None:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    number = float(value)
    if not math.isfinite(number) or number < 0:
        return None
    if integral:
        if not number.is_integer() or number > 9_223_372_036_854_775_807:
            return None
        return int(number)
    return number


def _codec(value: object) -> str | None:
    codec = _bounded_text(value, maximum=128)
    if codec is None or codec.lower() == "none":
        return None
    return codec


def _source_type(protocol: str | None) -> str:
    lowered = (protocol or "").lower()
    if "m3u8" in lowered or "hls" in lowered:
        return "hls"
    if "dash" in lowered or "mpd" in lowered:
        return "dash"
    if lowered in {"http", "https"}:
        return "direct_http"
    return "other"


def _sanitize_format(raw_format: object) -> dict[str, object] | None:
    if not isinstance(raw_format, dict) or raw_format.get("has_drm") is True:
        return None
    format_id = _bounded_text(
        raw_format.get("format_id"),
        maximum=256,
    )
    source_url = raw_format.get("url")
    if format_id is None or not isinstance(source_url, str) or not source_url:
        return None

    video_codec = _codec(raw_format.get("vcodec"))
    audio_codec = _codec(raw_format.get("acodec"))
    has_video = video_codec is not None
    has_audio = audio_codec is not None
    if not has_video and not has_audio:
        return None

    protocol = _bounded_text(raw_format.get("protocol"), maximum=64)
    dynamic_range = _bounded_text(
        raw_format.get("dynamic_range"),
        maximum=64,
    )
    frames_per_second = _finite_number(raw_format.get("fps"))
    is_hdr = (
        dynamic_range is not None
        and dynamic_range.lower() not in {"sdr", "none", "unknown"}
    )
    return {
        "format_id": format_id,
        "format_note": _redact_text(
            raw_format.get("format_note"),
            maximum=512,
        ),
        "extension": _bounded_text(raw_format.get("ext"), maximum=32),
        "container": _bounded_text(
            raw_format.get("container"),
            maximum=64,
        ),
        "video_codec": video_codec,
        "audio_codec": audio_codec,
        "width": _finite_number(raw_format.get("width"), integral=True),
        "height": _finite_number(raw_format.get("height"), integral=True),
        "resolution": _bounded_text(
            raw_format.get("resolution"),
            maximum=64,
        ),
        "frames_per_second": frames_per_second if frames_per_second and frames_per_second > 0 else None,
        "dynamic_range": dynamic_range,
        "is_hdr": is_hdr,
        "audio_bitrate_kbps": _finite_number(raw_format.get("abr")),
        "video_bitrate_kbps": _finite_number(raw_format.get("vbr")),
        "total_bitrate_kbps": _finite_number(raw_format.get("tbr")),
        "exact_file_size_bytes": _finite_number(
            raw_format.get("filesize"),
            integral=True,
        ),
        "approximate_file_size_bytes": _finite_number(
            raw_format.get("filesize_approx"),
            integral=True,
        ),
        "has_video": has_video,
        "has_audio": has_audio,
        "protocol": protocol,
        "source_type": _source_type(protocol),
        "language": _bounded_text(
            raw_format.get("language"),
            maximum=128,
        ),
    }


def _sanitize_formats(raw_formats: object) -> list[dict[str, object]]:
    if not isinstance(raw_formats, (list, tuple)):
        raise SafeExtractionFailure(
            "no_compatible_format",
            "No usable media formats were returned.",
        )
    if len(raw_formats) > _MAX_FORMATS:
        raise SafeExtractionFailure(
            "metadata_too_large",
            "The format list exceeds Illucet's safety limit.",
        )
    # extract_info returns formats in yt-dlp preference order, worst to best.
    # Preserve that ordering without exporting transport URLs or sort internals.
    formats = []
    for rank, raw_format in enumerate(raw_formats):
        sanitized = _sanitize_format(raw_format)
        if sanitized is not None:
            sanitized["extractor_preference_rank"] = rank
            formats.append(sanitized)
    if not formats:
        raise SafeExtractionFailure(
            "no_compatible_format",
            "No non-DRM audio or video formats are available.",
        )
    return formats


def _sanitize_thumbnails(raw_thumbnails: object) -> list[dict[str, object]]:
    if not isinstance(raw_thumbnails, (list, tuple)):
        return []
    if len(raw_thumbnails) > _MAX_THUMBNAILS:
        raise SafeExtractionFailure(
            "metadata_too_large",
            "The thumbnail list exceeds Illucet's safety limit.",
        )
    thumbnails: list[dict[str, object]] = []
    seen: set[tuple[object, ...]] = set()
    for raw_thumbnail in raw_thumbnails:
        if not isinstance(raw_thumbnail, dict):
            continue
        url = _safe_thumbnail_url(raw_thumbnail.get("url"))
        if url is None:
            continue
        thumbnail = {
            "url": url,
            "width": _finite_number(
                raw_thumbnail.get("width"),
                integral=True,
            ),
            "height": _finite_number(
                raw_thumbnail.get("height"),
                integral=True,
            ),
            "id": _bounded_text(raw_thumbnail.get("id"), maximum=256),
        }
        key = tuple(thumbnail.values())
        if key not in seen:
            seen.add(key)
            thumbnails.append(thumbnail)
    return thumbnails


def _sanitize_chapters(raw_chapters: object) -> list[dict[str, object]]:
    if not isinstance(raw_chapters, (list, tuple)):
        return []
    if len(raw_chapters) > _MAX_CHAPTERS:
        raise SafeExtractionFailure(
            "metadata_too_large",
            "The chapter list exceeds Illucet's safety limit.",
        )
    chapters: list[dict[str, object]] = []
    for raw_chapter in raw_chapters:
        if not isinstance(raw_chapter, dict):
            continue
        start = _finite_number(raw_chapter.get("start_time"))
        if start is None:
            continue
        chapters.append(
            {
                "title": _redact_text(
                    raw_chapter.get("title"),
                    maximum=1_024,
                ),
                "start_time_seconds": start,
                "end_time_seconds": _finite_number(
                    raw_chapter.get("end_time")
                ),
            }
        )
    return chapters


def _subtitle_records(
    raw_subtitles: object,
    *,
    automatic: bool,
) -> list[dict[str, object]]:
    if not isinstance(raw_subtitles, dict):
        return []
    if len(raw_subtitles) > _MAX_SUBTITLE_LANGUAGES:
        raise SafeExtractionFailure(
            "metadata_too_large",
            "The subtitle-language list exceeds Illucet's safety limit.",
        )
    records: list[dict[str, object]] = []
    for raw_language, raw_formats in raw_subtitles.items():
        language = _safe_subtitle_text(raw_language, maximum=128)
        if language is None or not isinstance(raw_formats, (list, tuple)):
            continue
        if len(raw_formats) > _MAX_SUBTITLE_FORMATS:
            raise SafeExtractionFailure(
                "metadata_too_large",
                "A subtitle format list exceeds Illucet's safety limit.",
            )
        track_id = _subtitle_identity(
            "subtitle",
            "automatic" if automatic else "manual",
            language,
        )
        formats: list[dict[str, object]] = []
        name: str | None = None
        seen_urls: set[str] = set()
        descriptor_occurrences: dict[tuple[str, str], int] = {}
        for raw_format in raw_formats:
            if not isinstance(raw_format, dict):
                continue
            url = _safe_subtitle_url(raw_format.get("url"))
            if url is None or url in seen_urls:
                continue
            seen_urls.add(url)
            extension = _safe_subtitle_text(
                raw_format.get("ext"),
                maximum=32,
            )
            format_name = _safe_subtitle_text(
                raw_format.get("name"),
                maximum=256,
            )
            if name is None:
                name = format_name
            descriptor = (extension or "", format_name or "")
            occurrence = descriptor_occurrences.get(descriptor, 0)
            descriptor_occurrences[descriptor] = occurrence + 1
            # Every subtitle delivery starts from WebVTT. Keep the original
            # descriptor numbering and track name so saved selections retain
            # their identities, but do not export unusable transport variants.
            if (extension or "").lower() != "vtt":
                continue
            formats.append(
                {
                    "format_id": _subtitle_identity(
                        "subtitle-format",
                        track_id,
                        extension,
                        format_name,
                        occurrence,
                    ),
                    "url": url,
                    "extension": extension,
                    "name": format_name,
                }
            )
        if not formats:
            continue
        records.append(
            {
                "track_id": track_id,
                "language": language,
                "name": name,
                "automatic": automatic,
                "formats": formats,
            }
        )
    return records


def _upload_date(value: object) -> str | None:
    upload_date = _bounded_text(value, maximum=16)
    if upload_date is None or not _SAFE_UPLOAD_DATE.fullmatch(upload_date):
        return None
    try:
        return datetime.strptime(upload_date, "%Y%m%d").date().isoformat()
    except ValueError:
        return None


def sanitize_metadata(
    info: object,
    *,
    normalized_input_url: str,
) -> dict[str, object]:
    """Project a raw yt-dlp info dict onto Illucet's stable safe schema."""

    if not isinstance(info, dict):
        raise SafeExtractionFailure(
            "invalid_metadata",
            "The extractor did not return a media record.",
        )
    if info.get("_type") in {"playlist", "multi_video"} or info.get(
        "entries"
    ) is not None:
        raise SafeExtractionFailure(
            "playlist_confirmation_required",
            "Playlist downloads require explicit item selection.",
        )

    video_id = _bounded_text(info.get("id"), maximum=256, required=True)
    assert video_id is not None
    if not _VIDEO_ID.fullmatch(video_id):
        raise SafeExtractionFailure(
            "invalid_metadata",
            "The extractor returned an invalid YouTube video identifier.",
        )
    title = _redact_text(info.get("title"), maximum=512)
    if title is None:
        raise SafeExtractionFailure(
            "invalid_metadata",
            "The extractor returned no media title.",
        )

    input_video_id = normalized_input_url.rsplit("/", 1)[-1]
    if "watch?v=" in normalized_input_url:
        input_video_id = normalized_input_url.rsplit("=", 1)[-1]
    if input_video_id != video_id:
        raise SafeExtractionFailure(
            "verification_mismatch",
            "The extracted video identifier does not match the requested URL.",
        )

    subtitles = _subtitle_records(
        info.get("subtitles"),
        automatic=False,
    )
    subtitles.extend(
        _subtitle_records(
            info.get("automatic_captions"),
            automatic=True,
        )
    )
    formats = _sanitize_formats(info.get("formats"))
    metadata = {
        "canonical_url": (
            f"https://www.youtube.com/watch?v={video_id}"
        ),
        "video_id": video_id,
        "title": title,
        "channel": _redact_text(info.get("channel"), maximum=512),
        "uploader": _redact_text(info.get("uploader"), maximum=512),
        "duration_seconds": _finite_number(info.get("duration")),
        "upload_date": _upload_date(info.get("upload_date")),
        "description": _redact_text(
            info.get("description"),
            maximum=_MAX_DESCRIPTION_CHARACTERS,
        ),
        "is_live": bool(info.get("is_live") is True),
        "live_status": _bounded_text(
            info.get("live_status"),
            maximum=64,
        ),
        "thumbnails": _sanitize_thumbnails(info.get("thumbnails")),
        "chapters": _sanitize_chapters(info.get("chapters")),
        "subtitles": subtitles,
        "formats": formats,
    }
    if len(
        json.dumps(
            metadata,
            ensure_ascii=False,
            separators=(",", ":"),
            sort_keys=True,
        ).encode("utf-8")
    ) > _MAX_OUTPUT_BYTES:
        raise SafeExtractionFailure(
            "metadata_too_large",
            "The extracted metadata exceeds Illucet's output limit.",
        )
    return metadata


def _playlist_availability(
    raw_entry: object,
    *,
    video_id: str | None,
    title: str | None,
) -> str:
    if not isinstance(raw_entry, dict):
        return "unavailable"
    lowered_title = (title or "").casefold()
    raw_availability = _bounded_text(
        raw_entry.get("availability"),
        maximum=64,
    )
    lowered_availability = (raw_availability or "").casefold()
    if "deleted video" in lowered_title:
        return "deleted"
    if (
        "private video" in lowered_title
        or lowered_availability
        in {
            "needs_auth",
            "premium_only",
            "subscriber_only",
        }
    ):
        return "privateVideo"
    if (
        video_id is None
        or raw_entry.get("is_unavailable") is True
        or lowered_availability in {"unavailable", "blocked"}
    ):
        return "unavailable"
    return "available"


def _playlist_thumbnail(raw_entry: object) -> str | None:
    if not isinstance(raw_entry, dict):
        return None
    direct = _safe_thumbnail_url(raw_entry.get("thumbnail"))
    if direct is not None:
        return direct
    thumbnails = raw_entry.get("thumbnails")
    if not isinstance(thumbnails, (list, tuple)):
        return None
    for thumbnail in reversed(thumbnails[:_MAX_THUMBNAILS]):
        if not isinstance(thumbnail, dict):
            continue
        safe_url = _safe_thumbnail_url(thumbnail.get("url"))
        if safe_url is not None:
            return safe_url
    return None


def _playlist_reported_count(info: dict[str, object]) -> int | None:
    for key in ("playlist_count", "n_entries", "entry_count"):
        value = _finite_number(info.get(key), integral=True)
        if isinstance(value, int):
            return value
    return None


def _bounded_playlist_entries(
    value: object,
    *,
    maximum_entries: int,
) -> tuple[list[object], bool]:
    if value is None:
        return [], False
    if isinstance(value, (str, bytes, dict)):
        raise SafeExtractionFailure(
            "invalid_metadata",
            "The extractor returned an invalid playlist entry list.",
        )
    try:
        iterator = iter(value)
    except TypeError:
        raise SafeExtractionFailure(
            "invalid_metadata",
            "The extractor returned an invalid playlist entry list.",
        ) from None

    entries: list[object] = []
    for raw_entry in iterator:
        _checkpoint()
        entries.append(raw_entry)
        if len(entries) > maximum_entries:
            return entries[:maximum_entries], True
    return entries, False


def _sanitize_playlist(
    info: object,
    *,
    intent: _PlaylistURLIntent,
    maximum_entries: int,
) -> dict[str, object]:
    if not isinstance(info, dict):
        raise SafeExtractionFailure(
            "invalid_metadata",
            "The extractor did not return a playlist record.",
        )
    raw_entries, had_sentinel = _bounded_playlist_entries(
        info.get("entries"),
        maximum_entries=maximum_entries,
    )
    entries: list[dict[str, object]] = []
    available_entry_count = 0
    all_available_entries_are_shorts = True
    for fallback_index, raw_entry in enumerate(raw_entries, start=1):
        _checkpoint()
        raw = raw_entry if isinstance(raw_entry, dict) else {}
        raw_index = _finite_number(
            raw.get("playlist_index"),
            integral=True,
        )
        index = (
            raw_index
            if isinstance(raw_index, int) and raw_index > 0
            else fallback_index
        )
        candidate_video_id = _bounded_text(raw.get("id"), maximum=256)
        video_id = (
            candidate_video_id
            if candidate_video_id is not None
            and _VIDEO_ID.fullmatch(candidate_video_id)
            else None
        )
        title = _redact_text(raw.get("title"), maximum=512)
        availability = _playlist_availability(
            raw_entry,
            video_id=video_id,
            title=title,
        )
        if intent.kind == "creatorReplays" and raw.get("live_status") != "was_live":
            availability = "unavailable"
        if title is None:
            if availability == "privateVideo":
                title = "Private video"
            elif availability == "deleted":
                title = "Deleted video"
            else:
                title = "Unavailable video"

        raw_url = _bounded_text(raw.get("url"), maximum=_MAX_URL_LENGTH)
        raw_webpage_url = _bounded_text(
            raw.get("webpage_url"),
            maximum=_MAX_URL_LENGTH,
        )
        entry_looks_short = any(
            "/shorts/" in candidate
            for candidate in (raw_url, raw_webpage_url)
            if candidate is not None
        )
        if availability == "available":
            available_entry_count += 1
            if not entry_looks_short:
                all_available_entries_are_shorts = False

        canonical_url = None
        if availability == "available" and video_id is not None:
            canonical_url = (
                f"https://www.youtube.com/watch?v={video_id}"
            )
        estimated_bytes = _finite_number(
            raw.get("filesize"),
            integral=True,
        )
        if estimated_bytes is None:
            estimated_bytes = _finite_number(
                raw.get("filesize_approx"),
                integral=True,
            )
        entries.append(
            {
                "id": f"{index}:{video_id or 'unavailable'}",
                "index": index,
                "video_id": video_id,
                "canonical_url": canonical_url,
                "title": title,
                "creator": _redact_text(
                    raw.get("channel") or raw.get("uploader"),
                    maximum=512,
                ),
                "duration_seconds": _finite_number(raw.get("duration")),
                "thumbnail_url": _playlist_thumbnail(raw),
                "estimated_bytes": estimated_bytes,
                "availability": availability,
                "upload_date": _upload_date(raw.get("upload_date")),
                "height": _finite_number(raw.get("height"), integral=True),
                "is_short": True if entry_looks_short or intent.kind == "creatorShorts" else raw.get("is_short") if isinstance(raw.get("is_short"), bool) else None,
                "is_live": raw.get("is_live") if isinstance(raw.get("is_live"), bool) else (raw.get("live_status") in {"is_live", "is_upcoming"}) if raw.get("live_status") is not None else None,
            }
        )

    reported_count = _playlist_reported_count(info)
    is_truncated = had_sentinel or (
        reported_count is not None
        and reported_count > len(raw_entries)
    )
    known_sizes = [
        entry["estimated_bytes"]
        for entry in entries
        if isinstance(entry["estimated_bytes"], int)
    ]
    estimated_total_bytes = sum(known_sizes) if known_sizes else None
    title = _redact_text(info.get("title"), maximum=512)
    if title is None:
        title = "YouTube playlist"
    kind = intent.kind
    if (
        kind == "playlist"
        and available_entry_count > 0
        and all_available_entries_are_shorts
    ):
        kind = "shorts"

    analysis = {
        "canonical_url": intent.canonical_url,
        "playlist_id": intent.playlist_id,
        "kind": kind,
        "referenced_video_id": intent.referenced_video_id,
        "title": title,
        "creator": _redact_text(
            info.get("channel") or info.get("uploader"),
            maximum=512,
        ),
        "thumbnail_url": _playlist_thumbnail(info),
        "reported_item_count": reported_count,
        "estimated_total_bytes": estimated_total_bytes,
        "entries": entries,
        "is_truncated": is_truncated,
    }
    if len(
        json.dumps(
            analysis,
            ensure_ascii=False,
            separators=(",", ":"),
            sort_keys=True,
        ).encode("utf-8")
    ) > _MAX_OUTPUT_BYTES:
        raise SafeExtractionFailure(
            "metadata_too_large",
            "The extracted playlist exceeds Illucet's output limit.",
        )
    return analysis


def _all_related_exceptions(error: BaseException) -> list[BaseException]:
    related: list[BaseException] = []
    current: BaseException | None = error
    seen: set[int] = set()
    while current is not None and id(current) not in seen and len(related) < 8:
        seen.add(id(current))
        related.append(current)
        nested: BaseException | None = None
        if isinstance(current, DownloadError):
            exc_info = current.exc_info
            if (
                isinstance(exc_info, tuple)
                and len(exc_info) >= 2
                and isinstance(exc_info[1], BaseException)
            ):
                nested = exc_info[1]
        current = nested or current.__cause__ or current.__context__
    return related


def classify_extraction_error(error: BaseException, *, playback: bool = False) -> SafeExtractionFailure:
    """Map yt-dlp failures without exposing its message or traceback."""

    related = _all_related_exceptions(error)
    provider_failure = next(
        (
            item
            for item in related
            if isinstance(
                item,
                illucet_ytdlp_provider.IllucetProviderFailure,
            )
        ),
        None,
    )
    if provider_failure is not None:
        reason = getattr(
            provider_failure,
            "reason",
            "provider_failure",
        )
        return SafeExtractionFailure(
            f"javascript_challenge_failure.{reason}",
            "The in-process JavaScript challenge could not be solved.",
            True,
        )
    if any(isinstance(item, GeoRestrictedError) for item in related):
        return SafeExtractionFailure(
            "regional_restriction",
            "This media is unavailable in the current region.",
        )
    if any(isinstance(item, UnsupportedError) for item in related):
        return SafeExtractionFailure(
            "unsupported_site",
            "No supported extractor accepted this URL.",
        )

    classification_text = " ".join(str(item)[:8_192] for item in related)
    lowered = classification_text.lower()
    statuses = {getattr(item, "status", getattr(item, "code", None)) for item in related
                if isinstance(item, (YTDLPHTTPError, UrllibHTTPError))}
    if playback:
        # DownloadError can wrap the HTTP status in its text instead of the
        # cause. Never let a timeout in the chain mask a denial of access.
        statuses.update(int(status) for status in re.findall(
            r"\bhttp error (401|403|408|412|425|429|451|500|502|503|504)\b", lowered))
    # A bot/IP check must never authorize Automatic to expose a saved account.
    verification = any(term in lowered for term in (
        "confirm you’re not a bot", "confirm you're not a bot", "confirm you are not a bot", "captcha"))
    if playback and verification and 429 not in statuses:
        return SafeExtractionFailure("verification_required", "YouTube requested verification.", False)
    if (playback and 429 in statuses) or verification or "too many requests" in lowered or "rate limit" in lowered:
        return SafeExtractionFailure("service_challenge", "The website is limiting or challenging this connection. Try again later.", False)
    if playback and statuses & {401, 403, 412, 451}:
        return SafeExtractionFailure("stream_refused", "YouTube declined this stream.", False)
    mappings = (
        (
            ("private video", "this video is private"),
            "private_media",
            "This media is private.",
            False,
        ),
        (
            (
                "sign in to watch",
                "sign in to view",
                "sign in to access",
                "login required",
                "login-required",
                "members-only",
            ),
            "login_required",
            "This media requires an authenticated account.",
            False,
        ),
        (
            ("age-restricted", "confirm your age", "age restriction"),
            "age_restriction",
            "This media is age restricted.",
            False,
        ),
        (
            (
                "not available in your country",
                "not available in your region",
                "geo restricted",
            ),
            "regional_restriction",
            "This media is unavailable in the current region.",
            False,
        ),
        (
            ("video has been removed", "removed by the uploader"),
            "removed_media",
            "This media has been removed.",
            False,
        ),
        (
            ("premiere will begin", "not yet available", "upcoming"),
            "live_stream_not_yet_available",
            "This live media is not available yet.",
            True,
        ),
        (
            ("live stream", "currently live", "is live"),
            "live_stream_in_progress",
            "This live stream is still in progress.",
            True,
        ),
        (
            ("no video formats", "requested format is not available"),
            "no_compatible_format",
            "No compatible media format is available.",
            True,
        ),
        (
            (
                "javascript challenge",
                "signature solving",
                "nsig extraction",
            ),
            "javascript_challenge_failure",
            "The in-process JavaScript challenge could not be solved.",
            True,
        ),
        (
            ("update to a newer version", "outdated"),
            "extractor_outdated",
            "The bundled extractor may be out of date.",
            True,
        ),
        (
            (
                "timed out",
                "network is unreachable",
                "name or service not known",
                "temporary failure in name resolution",
                "not connected to the internet",
            ),
            "network_failure",
            "The network request failed or timed out.",
            True,
        ),
    )
    for markers, code, message, retryable in mappings:
        if any(marker in lowered for marker in markers):
            return SafeExtractionFailure(code, message, retryable)
    if playback and (any(isinstance(item, (TimeoutError, ConnectionError)) for item in related)
                     or any(phrase in lowered for phrase in (
                         "connection reset by peer", "remote end closed connection", "connection refused",
                         "nodename nor servname provided", "temporary failure in name resolution"))):
        return SafeExtractionFailure("network_failure", "The network connection was interrupted.", True)
    if statuses & {401, 403, 412, 429}:
        # An HTTP refusal by itself does not establish account-only content.
        return SafeExtractionFailure("service_challenge", "The website refused or limited this connection. Try again later.", False)
    if statuses & {404, 410}:
        return SafeExtractionFailure("post_unavailable", "This media is unavailable or has been removed.", False)
    if statuses & {408, 425, 500, 502, 503, 504}:
        return SafeExtractionFailure("network_failure", "The website could not complete this request. Try again later.", True)
    if any(isinstance(item, ExtractorError) for item in related):
        return SafeExtractionFailure(
            "extraction_failed",
            "The media extractor could not analyze this URL.",
            True,
        )
    return SafeExtractionFailure(
        "unknown_internal_error",
        "An internal extraction error occurred.",
        True,
    )


def _options(logger: _SafeLogger) -> dict[str, object]:
    result = {
        "age_limit": 0,
        "allow_unplayable_formats": False,
        "allowed_extractors": ["youtube"],
        "cachedir": False,
        "check_formats": False,
        "compat_opts": set(),
        "debug_printtraffic": False,
        "enable_file_urls": False,
        "extract_flat": False,
        "extractor_retries": 1,
        "file_access_retries": 0,
        "fragment_retries": 0,
        "geo_bypass": False,
        "ignoreerrors": False,
        "ignore_no_formats_error": False,
        "js_runtimes": {},
        "logger": logger,
        "noplaylist": True,
        "no_warnings": True,
        "nocheckcertificate": False,
        "proxy": "",
        "prefer_insecure": False,
        "quiet": True,
        "remote_components": set(),
        "retries": 1,
        "simulate": True,
        "skip_download": True,
        "socket_timeout": 15,
        "verbose": False,
        "warn_when_outdated": False,
    }
    preferences = illucet_ytdlp_provider.active_engine_preferences.get()
    client = preferences.get("youtubeClient", "default")
    if client in {"web_safari", "web", "mweb", "ios", "tv"}:
        result["extractor_args"] = {"youtube": {"player_client": [client]}}
    import illucet_potoken
    illucet_potoken.configure_options(result)
    return result


def _playlist_options(
    logger: _SafeLogger,
    *,
    maximum_entries: int,
) -> dict[str, object]:
    options = _options(logger)
    options.update(
        {
            "allowed_extractors": ["youtube", "youtube:tab", "youtube:playlist"],
            "extract_flat": True,
            "ignoreerrors": True,
            "ignore_no_formats_error": True,
            "noplaylist": False,
            "playlistend": maximum_entries + 1,
        }
    )
    return options


def _watch_count(value: object) -> int | None:
    return value if type(value) is int and 0 <= value < 2**63 else None


def _watch_date(row: dict) -> str | None:
    date = _upload_date(row.get("upload_date"))
    timestamp = _finite_number(row.get("timestamp"))
    if date:
        return date + "T00:00:00Z"
    if timestamp and 0 < timestamp < 4_102_444_800:
        return datetime.fromtimestamp(timestamp, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    return None


def _watch_avatar(url: object) -> str | None:
    """Keep only the public channel picture ID. No arbitrary host or query."""
    if not isinstance(url, str):
        return None
    match = re.fullmatch(
        r"(?:https:)?//yt3\.(?:ggpht|googleusercontent)\.com/((?:ytc/)?[A-Za-z0-9_-]{8,300})"
        r"(?:=[sw][0-9][A-Za-z0-9_,=-]{0,180})?", url)
    return match[1] if match else None


def _watch_listing_creator(video, renderer, pictures):
    """Keep the byline and portrait of the owner of this exact search hit."""
    if (not isinstance(video, dict) or not isinstance(renderer, dict)
            or not isinstance(video.get("id"), str) or not _VIDEO_ID.fullmatch(video["id"])
            or video["id"] != (renderer.get("videoId") or renderer.get("contentId"))
            or video.get("ie_key") not in (None, "Youtube")):
        return
    lockup = traverse_obj(renderer, ("metadata", "lockupMetadataViewModel", {dict})) or {}
    portrait = traverse_obj(lockup, ("image", "decoratedAvatarViewModel", {dict})) or traverse_obj(
        renderer, ("avatar", "decoratedAvatarViewModel", {dict})) or {}
    legacy = traverse_obj(renderer, ("channelThumbnailSupportedRenderers",
                                    "channelThumbnailWithLinkRenderer", {dict})) or {}
    named = {}
    for key in ("shortBylineText", "longBylineText", "ownerText"):
        for run in traverse_obj(renderer, (key, "runs", ..., {dict})):
            owner = traverse_obj(run, ("navigationEndpoint", "browseEndpoint", "browseId", {str}))
            if owner and run.get("text"):
                named[owner] = run["text"]
    for text in traverse_obj(lockup, ("metadata", "contentMetadataViewModel", "metadataRows", ...,
                                      "metadataParts", ..., "text", {dict})):
        owner = traverse_obj(text, ("commandRuns", 0, "onTap", "innertubeCommand",
                                    "browseEndpoint", "browseId", {str}))
        if owner and text.get("content"):
            named[owner] = text["content"]
    linked = traverse_obj(portrait, ("rendererContext", "commandContext", "onTap", "innertubeCommand",
                                     "browseEndpoint", "browseId", {str})) or traverse_obj(
        legacy, ("navigationEndpoint", "browseEndpoint", "browseId", {str}))
    owner = video.get("channel_id") or (next(iter(named)) if len(named) == 1 else linked)
    if not isinstance(owner, str) or not re.fullmatch(r"UC[0-9A-Za-z_-]{22}", owner):
        return
    if named and owner not in named:
        return
    video["channel_id"] = owner
    if not (video.get("channel") or video.get("uploader")) and isinstance(named.get(owner), str):
        video["channel"] = named[owner]
    if (linked and linked != owner) or (not linked and len(named) > 1):
        return
    urls = (traverse_obj(portrait, ("avatar", "avatarViewModel", "image", "sources", ..., "url"))
            or traverse_obj(legacy, ("thumbnail", "thumbnails", ..., "url"))
            or traverse_obj(renderer, ("channelThumbnail", "thumbnails", ..., "url")))
    for url in urls or []:
        if picture := _watch_avatar(url):
            pictures[owner] = picture
            break


def _watch_related_blocked(item: dict) -> bool:
    return (("availability" in item and item["availability"] != "public")
            or item.get("isPlayable") is False or item.get("playableInEmbed") is False
            or any(item.get(key) for key in ("adBadge", "adMetadata", "adTrackingParams", "promotedLabel"))
            or any(item.get(key) is True for key in (
                "isPrivate", "isUnlisted", "isRestricted", "isMembersOnly", "isPremium", "isUnavailable",
                "isAgeRestricted", "isSponsored", "isAd", "isLive", "isUpcoming", "isMadeForKids",
                "madeForKids", "is_made_for_kids", "made_for_kids")))


def _watch_related_cards(rows):
    """Walk only the displayed recommendations and their known shelf containers."""
    if not isinstance(rows, list):
        return
    pending = [(0, row) for row in reversed(rows[:64])]
    for _ in range(192):
        if not pending:
            break
        depth, row = pending.pop()
        if not isinstance(row, dict) or len(row) != 1:
            continue
        kind, card = next(iter(row.items()))
        if not isinstance(card, dict) or _watch_related_blocked(card):
            continue
        if kind in {"lockupViewModel", "compactVideoRenderer", "videoRenderer", "shortsLockupViewModel", "reelItemRenderer"}:
            yield kind, card
            continue
        if depth == 3:
            continue
        if kind in {"itemSectionRenderer", "richShelfRenderer"}:
            children = card.get("contents")
        elif kind == "reelShelfRenderer":
            children = card.get("items")
        elif kind == "richItemRenderer":
            children = [card.get("content")]
        else:
            continue
        if isinstance(children, list):
            pending.extend((depth + 1, child) for child in reversed(children[:64]))


def _watch_related_video(kind: str, card: dict, current_id: str) -> dict | None:
    short = kind in {"shortsLockupViewModel", "reelItemRenderer"}
    details = traverse_obj(card, ("metadata", "lockupMetadataViewModel", {dict})) or {}
    if kind == "lockupViewModel":
        if card.get("contentType") != "LOCKUP_CONTENT_TYPE_VIDEO":
            return None
        video_id = card.get("contentId")
        command = traverse_obj(card, ("rendererContext", "commandContext", "onTap", "innertubeCommand", {dict}))
        title = traverse_obj(details, ("title", "content", {str}))
    elif kind == "shortsLockupViewModel":
        entity = card.get("entityId")
        match = re.fullmatch(r"shorts-shelf-item-([A-Za-z0-9_-]{11})", entity) if isinstance(entity, str) else None
        video_id = match[1] if match else None
        command = traverse_obj(card, ("onTap", "innertubeCommand", {dict}))
        title = traverse_obj(card, ("overlayMetadata", "primaryText", "content", {str}))
    else:
        video_id = card.get("videoId")
        command = card.get("navigationEndpoint")
        title = traverse_obj(card, (("headline", "title") if short else "title", "simpleText", {str}), get_all=False)
        if title is None:
            title = "".join(traverse_obj(card, (("headline", "title") if short else "title", "runs", ..., "text", {str})))
    if (not isinstance(video_id, str) or not _VIDEO_ID.fullmatch(video_id) or video_id == current_id
            or any(key in card and card[key] != video_id for key in ("videoId", "contentId"))
            or not isinstance(command, dict)
            or any(key in command for key in ("watchPlaylistEndpoint", "urlEndpoint", "browseEndpoint", "commandExecutorCommand"))):
        return None
    route = "reelWatchEndpoint" if short else "watchEndpoint"
    endpoint = command.get(route)
    if (not isinstance(endpoint, dict) or endpoint.get("videoId") != video_id or _watch_related_blocked(endpoint)
            or ("watchEndpoint" if short else "reelWatchEndpoint") in command
            or any(key in endpoint for key in ("playlistId", "playlistSetVideoId", "startRadio"))):
        return None
    target = traverse_obj(command, ("commandMetadata", "webCommandMetadata", "url", {str}))
    if target is not None:
        # Trust only the exact ordinary watch or Short destination. Never keep
        # this string or any of the renderer's tracking data in the result.
        if len(target) > _MAX_URL_LENGTH:
            return None
        try:
            address = urlsplit(target)
            query = parse_qs(address.query, keep_blank_values=True, max_num_fields=64)
        except ValueError:
            return None
        exact = address.path == "/shorts/" + video_id if short else (
            address.path == "/watch" and query.get("v") == [video_id])
        if address.scheme or address.netloc or address.fragment or "list" in query or not exact:
            return None

    thumbnail_badges = traverse_obj(card, ("contentImage", "thumbnailViewModel", "overlays", ..., (
        ("thumbnailBottomOverlayViewModel", "badges"), ("thumbnailOverlayBadgeViewModel", "thumbnailBadges")),
        ..., "thumbnailBadgeViewModel", {dict}))
    badges = (
        *traverse_obj(thumbnail_badges, (..., ("badgeStyle", "text"), {str})),
        *traverse_obj(card, (("badges", "ownerBadges"), ..., "metadataBadgeRenderer", ("label", "style"), {str})),
        *traverse_obj(details, ("metadata", "contentMetadataViewModel", "metadataRows", ...,
                                "badges", ..., "badgeViewModel", ("badgeStyle", "text"), {str})),
        *traverse_obj(card, ("thumbnailOverlays", ..., "thumbnailOverlayTimeStatusRenderer", "style", {str})),
    )
    if any(re.search(r"\b(?:private|unlisted|restricted|unavailable|members?|premium|sponsored|promoted|ad|upcoming|live)\b",
                     re.sub(r"[_-]", " ", value.lower())) for value in badges):
        return None
    if not isinstance(title, str) or "://" in title:
        return None

    parts = traverse_obj(details, ("metadata", "contentMetadataViewModel", "metadataRows", ...,
                                   "metadataParts", ..., {dict}))
    labels = traverse_obj(card, (
        (("overlayMetadata", "secondaryText", "content"), ("viewCountText", "simpleText"),
         ("shortViewCountText", "simpleText"), ("publishedTimeText", "simpleText")), {str}))
    labels += traverse_obj(parts, (..., (("text", "content"), "accessibilityLabel"), {str}))
    views = next((parse_count(label) for label in labels
                  if re.fullmatch(r"[\d.,]+\s*[KMB]?\s+views?", label.strip(), re.I)), None)
    if views is None:
        # Compact cards show “2.4M” with the unit only in the spoken label.
        # Do not classify other numbers such as a creator name as views.
        for part in parts:
            short_count = traverse_obj(part, ("text", "content", {str}))
            spoken = part.get("accessibilityLabel")
            if (isinstance(spoken, str) and re.search(r"\bviews?\b", spoken, re.I)
                    and short_count and re.fullmatch(r"[\d.,]+\s*[KMB]?", short_count, re.I)):
                views = parse_count(short_count)
                break
    fields = {"id": video_id, "title": title, "is_short": short, "view_count": views}
    # Use the ordinary listing labels. Never infer a Short from length, or
    # copy a renderer URL into the catalog just to show its duration.
    times = traverse_obj(thumbnail_badges, (..., "text", {str})) + traverse_obj(
        card, (("lengthText", "lengthTextOverlay"), "simpleText", {str}))
    fields["duration"] = next((parse_duration(value) for value in times
                               if re.fullmatch(r"(?:\d{1,3}:)?\d{1,2}:[0-5]\d", value)), None)
    for label in labels:
        if re.fullmatch(r"\d{1,4} (?:second|minute|hour|day|week|month|year)s? ago", label, re.I):
            from yt_dlp.extractor.youtube import YoutubeIE
            # Optional display data cannot be a requirement for playback
            # when a newer extractor changes its date parser.
            parse_age = getattr(YoutubeIE, "extract_relative_time", None)
            when = parse_age(label.lower()) if callable(parse_age) else None
            if isinstance(when, datetime):
                fields["timestamp"] = when.replace(tzinfo=timezone.utc).timestamp()
            break
    if short:
        fields["thumbnails"] = traverse_obj(card, (
            (("thumbnail", "sources"), ("thumbnail", "thumbnails"),
             ("thumbnailViewModel", "image", "sources")), ..., {dict}))
    pictures = {}
    _watch_listing_creator(fields, dict(card, videoId=video_id) if kind == "shortsLockupViewModel" else card, pictures)
    if kind == "lockupViewModel" and fields.get("channel_id") and not fields.get("channel") and len(parts) > 1:
        # Some cards link the channel only on its avatar. Accept an unlinked
        # byline only when it precedes the statistics on this same card.
        first = traverse_obj(parts, (0, "text", {dict})) or {}
        name = first.get("content")
        if (not first.get("commandRuns") and isinstance(name, str)
                and not re.search(r"\b(?:views?|ago)\b", name, re.I)
                and not re.search(r"\b(?:views?|ago)\b", str(parts[0].get("accessibilityLabel", "")), re.I)
                and (views is not None or "timestamp" in fields)):
            fields["channel"] = name
    if isinstance(fields.get("channel"), str) and "://" in fields["channel"]:
        fields.pop("channel")
    return _watch_video(fields, pictures)


def _watch_related(initial, video_id: str) -> list[dict]:
    if (not isinstance(initial, dict) or _watch_related_blocked(initial)
            or traverse_obj(initial, ("currentVideoEndpoint", "watchEndpoint", "videoId", {str})) != video_id):
        return []
    rows = traverse_obj(initial, ("contents", "twoColumnWatchNextResults", "secondaryResults", "secondaryResults", "results", {list}))
    related, seen = [], set()
    shorts = 0
    for kind, card in _watch_related_cards(rows):
        _checkpoint()
        try:
            item = _watch_related_video(kind, card, video_id)
        except (SafeExtractionFailure, ValueError, TypeError, OverflowError, AttributeError, LookupError, OSError):
            continue
        if item is None or item["id"] in seen:
            continue
        seen.add(item["id"])
        if len(related) == _WATCH_RELATED_MAX:
            if not item["isShort"]:
                continue
            # Reserve up to four places for an eligible shelf later in the
            # response while preserving the order of the retained cards.
            index = next(index for index in range(len(related) - 1, -1, -1) if not related[index]["isShort"])
            related.pop(index)
        related.append(item)
        shorts += item["isShort"]
        if len(related) == _WATCH_RELATED_MAX and shorts >= 4:
            break
    return related


def _watch_fit_related(result: dict, related: list[dict]) -> None:
    def size(value: object) -> int:
        return len(json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode("utf-8"))

    # Leave room for the bridge envelope and the additional field's name.
    remaining = min(_WATCH_RELATED_BYTES, _WATCH_STREAM_RESPONSE_BYTES - size(result) - 64) - 2
    kept = []
    for item in related:
        remaining -= size(item) + bool(kept)
        if remaining < 0:
            break
        kept.append(item)
    if kept:
        result["related"] = kept


def _watch_early_counts(initial: dict, video_id: str, emit_event: Callable, read_count: Callable) -> None:
    """Forward only public counts for the exact page, before the media catalog."""
    current = traverse_obj(initial, ("currentVideoEndpoint", "watchEndpoint", "videoId"), get_all=False)
    if current != video_id:
        return
    rows = traverse_obj(initial, ("contents", "twoColumnWatchNextResults", "results", "results",
                                  "contents", ..., {dict})) or []
    # Limit these lookups to the current video's own actions and discussion.
    # Recommendations and the text of the description can also contain counts.
    likes = traverse_obj(rows, (..., "videoPrimaryInfoRenderer", "videoActions", "menuRenderer",
        "topLevelButtons", ..., "segmentedLikeDislikeButtonViewModel", "likeButtonViewModel",
        "likeButtonViewModel", "toggleButtonViewModel", "toggleButtonViewModel", "defaultButtonViewModel",
        "buttonViewModel", "accessibilityText", {str}, {parse_count}), get_all=False)
    comments = traverse_obj(rows, (..., "itemSectionRenderer", "contents", ...,
        "commentsEntryPointHeaderRenderer", "commentCount"), get_all=False)
    if comments is None:
        comments = traverse_obj(initial, ("engagementPanels",
            lambda _, v: v["engagementPanelSectionListRenderer"]["panelIdentifier"] in
            ("comment-item-section", "engagement-panel-comments-section"), "engagementPanelSectionListRenderer",
            "header", "engagementPanelTitleHeaderRenderer", "contextualInfo"), get_all=False)
    likes, total = _watch_count(likes), _watch_count(read_count(comments)) if comments else None
    if likes is not None or total is not None:
        emit_event("watch_counts", id=video_id, likes=likes, comments=total)


def _watch_artwork(ydl: YoutubeDL, *, search: bool, search_ie=None, discussion: list | None = None,
                   related: tuple[str, list] | None = None, reply_links: dict | None = None,
                   emit_event: Callable | None = None, caption_only: bool = False,
                   caption_hints: set[str] | None = None, next_top: list[str] | None = None) -> dict[str, str]:
    """Read channel images already on the public page, without making a
    channel request per row. Scope the renderer hooks to this one extractor.
    Only attach an image to the exact owner returned for that video.
    """
    pictures = {}
    if not isinstance(ydl, YoutubeDL):
        return pictures
    from yt_dlp.extractor.youtube import YoutubeSearchIE, YoutubeIE

    def record(channel, urls):
        if not isinstance(channel, str) or not re.fullmatch(r"UC[0-9A-Za-z_-]{22}", channel):
            return
        for url in urls:
            if picture := _watch_avatar(url):
                pictures[channel] = picture
                return

    if search:
        base = search_ie or YoutubeSearchIE

        class WatchSearch(base):
            @classmethod
            def ie_key(cls):
                return base.ie_key()

            def _extract_video(self, renderer, *args, **kwargs):
                video = super()._extract_video(renderer, *args, **kwargs)
                _watch_listing_creator(video, renderer, pictures)
                return video

            def _extract_lockup_view_model(self, view_model):
                video = super()._extract_lockup_view_model(view_model)
                _watch_listing_creator(video, view_model, pictures)
                return video

        ydl.add_info_extractor(WatchSearch())
    else:
        class WatchDetails(_watch_reader(YoutubeIE, reply_links, next_top)):
            @classmethod
            def ie_key(cls):
                return YoutubeIE.ie_key()

            # A stream or discussion never needs yt-dlp to enumerate subtitle
            # formats. Drop the menu before its caption provider runs. Only
            # the on-demand reader may format published, original VTT links.
            _SUBTITLE_FORMATS = ("vtt",) if caption_only else ()

            def _extract_player_responses(self, *args, **kwargs):
                result = super()._extract_player_responses(*args, **kwargs)
                if isinstance(result, tuple) and result:
                    if caption_only:
                        for tracks in traverse_obj(result[0], (
                                ..., "captions", "playerCaptionsTracklistRenderer", {dict})) or []:
                            tracks.pop("translationLanguages", None)
                    else:
                        for response in result[0]:
                            if not isinstance(response, dict) or not response.pop("captions", None):
                                continue
                            if caption_hints is not None:
                                owner = traverse_obj(response, ("videoDetails", "videoId", {str}))
                                if owner:
                                    caption_hints.add(owner)
                return result

            def _download_initial_data(self, video_id, *args, **kwargs):
                initial = super()._download_initial_data(video_id, *args, **kwargs)
                if related is not None and video_id == related[0]:
                    if emit_event is not None:
                        _watch_early_counts(initial, video_id, emit_event, self._get_count)
                    related[1][:] = _watch_related(initial, video_id)
                if discussion is not None:
                    # Only the public comment section is needed for yt-dlp's next
                    # request. Never hold the player, page, config or session.
                    for section in traverse_obj(initial, (
                            "contents", "twoColumnWatchNextResults", "results", "results",
                            "contents", ..., "itemSectionRenderer", {dict})) or []:
                        if (section.get("sectionIdentifier") == "comment-item-section"
                                and self._extract_continuation(section)
                                and len(json.dumps(section)) <= 16_384):
                            discussion[:] = [{"itemSectionRenderer": section}]
                            break
                owner = traverse_obj(initial, (
                    "contents", "twoColumnWatchNextResults", "results", "results", "contents", ...,
                    "videoSecondaryInfoRenderer", "owner", "videoOwnerRenderer"), get_all=False)
                record(traverse_obj(owner, ("navigationEndpoint", "browseEndpoint", "browseId")),
                       traverse_obj(owner, ("thumbnail", "thumbnails", ..., "url")) or [])
                return initial

        ydl.add_info_extractor(WatchDetails())
    return pictures


def _watch_video(row: dict, pictures: dict[str, str] | None = None) -> dict | None:
    video_id = row.get("id")
    title = _redact_text(row.get("title"), maximum=512)
    if (not isinstance(video_id, str) or not _VIDEO_ID.fullmatch(video_id)
            or not title or len(title.encode()) > 512 or row.get("ie_key") not in (None, "Youtube")
            or _playlist_availability(row, video_id=video_id, title=title) != "available"):
        return None
    creator = _redact_text(row.get("channel") or row.get("uploader"), maximum=512)
    duration = _finite_number(row.get("duration"))
    result = {
        "id": video_id, "title": title,
        "creator": creator if creator and len(creator.encode()) <= 512 else None,
        "duration": duration if duration is not None and duration >= 0 else None,
        "isShort": row.get("is_short") is True or any(
            isinstance(row.get(key), str) and f"/shorts/{video_id}" in row[key]
            for key in ("url", "webpage_url")
        ),
    }
    handle = row.get("uploader_id")
    channel = row.get("channel_id")
    # Only keep a small content label for offline history filters. Do not
    # persist the raw extractor categories or attach arbitrary metadata.
    categories = row.get("categories")
    if row.get("media_type") == "podcast" or re.search(r"\bpodcasts?\b", title, re.I):
        result["genre"] = "podcast"
    elif (isinstance(categories, list) and "Music" in categories) or row.get("track"):
        result["genre"] = "music"
    if isinstance(handle, str) and re.fullmatch(r"@[\w.\-·]{1,80}", handle):
        result["handle"] = handle
    if isinstance(channel, str) and re.fullmatch(r"UC[0-9A-Za-z_-]{22}", channel):
        result["channelID"] = channel
        if pictures and channel in pictures:
            result["avatarID"] = pictures[channel]
    if (views := _watch_count(row.get("view_count"))) is not None:
        result["views"] = views
    if date := _watch_date(row):
        result["publishedAt"] = date
    # Carry only the public rendition name. Never pass a thumbnail URL,
    # query, authentication material or transport dictionary into history.
    if result["isShort"] and isinstance(row.get("thumbnails"), list):
        for image in row["thumbnails"][:10]:
            if not isinstance(image, dict) or not isinstance(image.get("url"), str):
                continue
            match = re.fullmatch(
                rf"(?:https:)?//i\.ytimg\.com/(?:vi|vi_webp)/{video_id}/(oar[1-3]|oardefault|sardefault)\.(?:jpg|webp)(?:\?.*)?",
                image["url"])
            if match:
                result["portrait"] = match[1]
                break
    return result


def _watch_check_tls() -> None:
    if (ytdlp_dependencies.certifi is None or ytdlp_dependencies.certifi.where() != certifi.where()
            or not os.path.isfile(certifi.where())):
        raise SafeExtractionFailure("tls_configuration_failed", "The bundled TLS certificate store is unavailable.")


def _watch_listing_client(options: dict[str, Any]) -> YoutubeDL:
    # The normal search reader is installed by _watch_artwork. Only
    # hashtag listings need the tab reader. Keep each query independent.
    from yt_dlp.extractor.youtube import YoutubeTabIE
    ydl = YoutubeDL(options, auto_init=False)
    if "youtube:tab" in options["allowed_extractors"]:
        ydl.add_info_extractor(YoutubeTabIE())
    return ydl


def watch_search(
    request: dict[str, Any], *, ydl_factory: Callable[[dict[str, object]], object] = _watch_listing_client,
) -> list[dict[str, object]]:
    """Guest-only flat search. No transport fields or download sessions cross this boundary."""
    query = request.get("query")
    page = request.get("page", 0)
    shorts = request.get("shorts", False)
    if (set(request) - {"action", "query", "page", "shorts"} or not isinstance(query, str)
            or not query.strip() or not query.isprintable() or "://" in query or len(query.encode()) > 300
            or type(shorts) is not bool or (shorts and not re.fullmatch(r"[a-zA-Z0-9_]{1,48}", query))
            or type(page) is not int or not 0 <= page < 5):
        raise SafeExtractionFailure("invalid_request", "Enter a shorter YouTube search.")
    _watch_check_tls()
    _checkpoint()
    logger = _SafeLogger(capture_access_failure=True)
    limit = 12 if shorts else 20
    options = _playlist_options(logger, maximum_entries=limit)
    options.setdefault("extractor_args", {}).setdefault("youtubetab", {})["approximate_date"] = ["true"]
    options.update(allowed_extractors=["youtube:tab" if shorts else "youtube:search", "youtube"], playliststart=page * limit + 1,
                   playlistend=(page + 1) * limit, ignoreerrors=False)
    url = (f"https://www.youtube.com/hashtag/{query}/shorts" if shorts
           else f"ytsearch{(page + 1) * limit}:{query.strip()}")
    with ydl_factory(options) as ydl:
        pictures = _watch_artwork(ydl, search=True) if not shorts else {}
        info = ydl.extract_info(url, download=False)
    if not isinstance(info, dict):
        raise logger.access_failure or SafeExtractionFailure("search_failed", "YouTube search is unavailable.")
    rows, _ = _bounded_playlist_entries(info.get("entries"), maximum_entries=limit)
    result = []
    seen = set()
    for row in rows:
        if not isinstance(row, dict):
            continue
        video = _watch_video(row, pictures)
        if not video or video["id"] in seen or (shorts and not video["isShort"]):
            continue
        seen.add(video["id"])
        result.append(video)
    return result


def _watch_text(value: object, maximum: int) -> str | None:
    if not isinstance(value, str):
        return None
    shortened = value[:maximum].encode("utf-8")[:maximum].decode("utf-8", errors="ignore")
    return _redact_text(shortened, maximum=maximum)


def _watch_comments(rows: object, limit: int, *, reply_to: str | None = None) -> list[dict]:
    # Only in-memory plain text is returned. Drop URLs, avatars, attachments,
    # duplicate entries and replies whose parent isn't in this response.
    if not isinstance(rows, (tuple, list)):
        return []
    result = []
    seen = {reply_to} if reply_to else set()
    for row in rows[:limit]:
        _checkpoint()
        if not isinstance(row, dict) or (reply_to and row.get("parent") != reply_to):
            continue
        key = row.get("id")
        parent = row.get("parent")
        text = _watch_text(row.get("text"), 6_000)
        if (not text or not isinstance(key, str) or not re.fullmatch(r"[a-zA-Z0-9_.\-]{1,200}", key)
                or key in seen or (parent not in ("root", None) and (not isinstance(parent, str) or parent not in seen))):
            continue
        seen.add(key)
        result.append({
            "id": key, "parent": None if parent == "root" else parent,
            "author": _watch_text(row.get("author"), 400) or "YouTube viewer",
            "avatarID": _watch_avatar(row.get("author_thumbnail")),
            "text": text, "likes": _watch_count(row.get("like_count")),
            "publishedAt": _watch_date(row),
            "creator": row.get("author_is_uploader") is True,
            "pinned": row.get("is_pinned") is True,
        })
    return result


def _watch_caption(info: dict, video_id: str, language: str) -> str | None:
    """Pick a published VTT track for this exact video. Never synthesize a URL."""
    candidates = []
    for automatic, key in enumerate(("subtitles", "automatic_captions")):
        tracks = info.get(key)
        if not isinstance(tracks, dict):
            continue
        for code, formats in tracks.items():
            if not isinstance(code, str) or not isinstance(formats, list) or code == "live_chat":
                continue
            for item in formats:
                if not isinstance(item, dict) or item.get("ext") != "vtt" or _watch_has_bound_request(item):
                    continue
                url = _safe_subtitle_url(item.get("url"))
                if not url or len(url.encode()) > 4096:
                    continue
                parts = urlsplit(url)
                query = parse_qs(parts.query, keep_blank_values=True)
                if (parts.hostname not in ("www.youtube.com", "youtube.com") or parts.port not in (None, 443)
                        or parts.path != "/api/timedtext" or parts.fragment or query.get("v") != [video_id]
                        or query.get("fmt") != ["vtt"] or "tlang" in query):
                    continue
                matches = code.lower().split("-")[0] == language
                candidates.append(((not matches, automatic), url))
                break
    return min(candidates, key=lambda pair: pair[0])[1] if candidates else None


def _watch_resolution(item: dict) -> int:
    """Use the short edge for portrait clips, e.g. 1080 x 1920 is 1080p."""
    width, height = item.get("width"), item.get("height")
    if type(height) is not int or not 144 <= height <= 8192:
        return 0
    if width is None:
        return height if height <= 1080 else 0
    if type(width) is not int or not 144 <= width <= 8192:
        return 0
    edge = min(width, height)
    return edge if edge <= 2160 else 0


def _watch_has_bound_request(item: dict) -> bool:
    headers = item.get("http_headers", {})
    return (item.get("cookies") is not None or item.get("request_data") is not None
            or not isinstance(headers, dict) or any(str(name).strip().lower() in
                {"authorization", "proxy-authorization", "cookie"} for name in headers))


def _watch_adaptive_sources(formats: list[dict]) -> list[dict]:
    """Give AVPlayer the original multivariant playlist for split HLS audio.

    A video-only rendition would play silently. Require its audio sibling on
    the very same validated master. Never splice URLs or combine manifests.
    """
    groups = {}
    invalid = set()
    for item in formats:
        if item.get("protocol") not in ("m3u8", "m3u8_native") or not item.get("manifest_url"):
            continue
        try:
            master = _resolved_media_url(item["manifest_url"])
        except SafeExtractionFailure:
            continue
        if (item.get("has_drm") not in (None, False) or item.get("is_from_start")
                or item.get("preference") == -10 or _watch_has_bound_request(item)
                or item.get("hls_aes") is not None or item.get("impersonate") is not None
                or item.get("extra_param_to_segment_url") or item.get("extra_param_to_key_url")
                or item.get("hls_media_playlist_data") is not None):
            invalid.add(master)
            continue
        try:
            _resolved_media_url(item.get("url"))
            deadline = _availability_deadline(item.get("available_at"))
        except SafeExtractionFailure:
            invalid.add(master)
            continue
        group = groups.setdefault(master, {"audio": False, "height": 0, "availableAt": None})
        if deadline is not None:
            group["availableAt"] = max(deadline, group["availableAt"] or 0)
        if item.get("vcodec") == "none" and item.get("acodec") != "none":
            group["audio"] = True
        height = _watch_resolution(item)
        if (item.get("ext") == "mp4" and height
                and str(item.get("vcodec")).lower().startswith(("avc1", "h264", "hvc1", "hev1"))):
            group["height"] = max(height, group["height"])
    return [{"url": master, "height": group["height"], "hls": True, "availableAt": group["availableAt"]}
            for master, group in groups.items() if master not in invalid and group["height"] and group["audio"]]


def _watch_separate_source(formats: list[dict], video_id: str, language: str) -> dict | None:
    """Pick complete, directly playable MP4 tracks from one verified public item.

    Never combine playlists, fragments, cookies, protected media or responses
    from separate extractions. AVFoundation checks timing before playback.
    """
    videos, audio = [], {}
    for item in formats:
        if (item.get("protocol") != "https" or item.get("has_drm") not in (None, False)
                or item.get("preference") == -10 or item.get("is_from_start")
                or item.get("video_id", video_id) != video_id or _watch_has_bound_request(item)
                or any(item.get(key) is not None for key in (
                    "fragments", "fragment_base_url", "manifest_url",
                    "hls_aes", "impersonate", "extra_param_to_segment_url", "extra_param_to_key_url"))):
            continue
        if any(str(name).strip().lower() == "range" for name in item.get("http_headers", {})):
            continue
        try:
            url = _resolved_media_url(item.get("url"))
            deadline = _availability_deadline(item.get("available_at"))
        except SafeExtractionFailure:
            continue
        parts = urlsplit(url)
        if not (parts.hostname or "").endswith(".googlevideo.com") or parts.fragment:
            continue
        query = parse_qs(parts.query, keep_blank_values=True)
        if "range" in query or "v" in query and query["v"] != [video_id]:
            continue
        identity = query.get("id", [None])
        if len(identity) != 1 or identity == [""]:
            continue
        vcodec, acodec = str(item.get("vcodec", "")).lower(), str(item.get("acodec", "")).lower()
        if (item.get("ext") == "mp4" and acodec == "none" and vcodec.startswith(("avc1", "h264", "hvc1", "hev1"))
                and 0 < (height := _watch_resolution(item)) <= 1080):
            videos.append((height, identity[0], url, deadline))
        elif (item.get("ext") in ("m4a", "mp4") and vcodec == "none" and acodec.startswith(("mp4a", "aac"))):
            preferred = str(item.get("language") or "").split("-")[0].lower() == language
            previous = audio.get(identity[0])
            # Later formats have higher extractor preference within a language.
            if previous is None or preferred or not previous[0]:
                audio[identity[0]] = (preferred, url, deadline)
    for height, token, movie, first in sorted(videos, key=lambda row: row[0], reverse=True):
        pair = audio.get(token)
        if pair is None or movie == pair[1]:
            continue
        _, sound, second = pair
        when = max((stamp for stamp in (first, second) if stamp is not None), default=None)
        return {"url": movie, "audioURL": sound, "height": height, "hls": False, "availableAt": when}
    return None


# Public reads can overlap I/O. Only lock the in-memory comment handoffs
# for the exact video, never extraction, callbacks, or network access.
# No media URLs or credentials.
_watch_handoff_lock = threading.Lock()
_watch_discussion: dict[str, tuple[float, dict, list]] = {}
# Only opaque public continuations returned with a visible parent. Never
# persist them, send them to the app or accept them from a caller.
_watch_reply_links: OrderedDict[tuple[str, str], tuple[float, str]] = OrderedDict()
_watch_top_links: OrderedDict[tuple[str, str], tuple[float, str]] = OrderedDict()


def _watch_reader(base, links: dict | None, next_top: list[str] | None = None):
    if links is None:
        return base

    class InitialPage(base):
        @classmethod
        def ie_key(cls):
            return base.ie_key()

        @classmethod
        def _extract_continuation(cls, renderer):
            continuation = super()._extract_continuation(renderer)
            # Once the reader has yielded the first actual batch, stop at
            # the server's page boundary. Never follow it for a prediction.
            if (next_top is not None and continuation and isinstance(renderer, dict)
                    and renderer.keys() == {"contents"} and isinstance(renderer["contents"], list)
                    and any(isinstance(row, dict) and row.keys() & {
                        "commentThreadRenderer", "commentRenderer", "commentViewModel"
                    } for row in renderer["contents"])):
                token = continuation.get("continuation")
                if isinstance(token, str) and re.fullmatch(r"[A-Za-z0-9_.%+/=-]{1,8192}", token):
                    next_top[:] = [token]
                return None
            return continuation

        def _comment_entries(self, root_continuation_data, ytcfg, video_id, parent=None, tracker=None, depth=1):
            if parent is None or (parent == "" and depth == 1):
                if self._extract_continuation(root_continuation_data):
                    yield from super()._comment_entries(root_continuation_data, ytcfg, video_id, parent, tracker, depth)
                return
            # Delay each extra network round trip until the thread is opened.
            if depth == 2 and len(links) < 60 and isinstance(parent, str):
                continuation = super()._extract_continuation(root_continuation_data) or {}
                token = continuation.get("continuation")
                if isinstance(token, str) and re.fullmatch(r"[A-Za-z0-9_.%+/=-]{1,8192}", token):
                    links[(video_id, parent)] = token

    return InitialPage


def _watch_thread_page(summary: dict, rows: object, limit: int, links: dict | None,
                       next_top: list[str] | None = None) -> dict:
    comments = _watch_comments(rows, limit)
    result = dict(summary, comments=comments, commentsAvailable=isinstance(rows, list))
    if next_top and comments and len(rows) <= limit and comments[-1]["parent"] is None:
        key = (summary["video"]["id"], comments[-1]["id"])
        with _watch_handoff_lock:
            _watch_top_links[key] = (time.monotonic() + 120, next_top[0])
            _watch_top_links.move_to_end(key)
            while len(_watch_top_links) > 36:
                _watch_top_links.popitem(last=False)
        result["hasMoreTop"] = True
    if links:
        with _watch_handoff_lock:
            expiry = time.monotonic() + 300
            for row in comments:
                key = (summary["video"]["id"], row["id"])
                if row["parent"] is None and key in links:
                    row["hasReplies"] = True
                    _watch_reply_links[key] = (expiry, links[key])
                    _watch_reply_links.move_to_end(key)
            while len(_watch_reply_links) > 192:
                _watch_reply_links.popitem(last=False)
    return result


def _watch_more_top(video_id: str, after: str, ydl_factory: Callable) -> dict:
    """One small continuation for the playing item, never a second watch page."""
    with _watch_handoff_lock:
        _expire_watch_discussion()
        pending = _watch_top_links.get((video_id, after))
    if not pending or pending[0] <= time.monotonic():
        raise SafeExtractionFailure("post_unavailable", "Refresh the comments first.")
    options = _options(_SafeLogger(capture_access_failure=True))
    options.update(getcomments=True, socket_timeout=3, retries=0, extractor_retries=0)
    options.setdefault("extractor_args", {}).setdefault("youtube", {}).update(
        comment_sort=["top"], max_comments=["13", "12", "8", "3", "2"])
    links = {}
    with ydl_factory(options) as ydl:
        from yt_dlp.extractor.youtube import YoutubeIE
        reader = _watch_reader(YoutubeIE, links, [])(ydl)
        reader.initialize()
        root = {"continuations": [{"nextContinuationData": {"continuation": pending[1]}}]}
        # Empty parent reads top-level rows without replaying the sort header.
        entries = reader._comment_entries(root, {}, video_id, parent="")
        rows = list(itertools.islice(entries, 13))
        _checkpoint()
    page = _watch_thread_page({"video": {"id": video_id}}, rows, 12, links)
    return {"id": video_id, "afterTop": after,
            "comments": [row for row in page["comments"] if row["parent"] is None and row["id"] != after]}


def _watch_replies(video_id: str, parent: str, ydl_factory: Callable) -> dict:
    with _watch_handoff_lock:
        _expire_watch_discussion()
        pending = _watch_reply_links.get((video_id, parent))
    if not pending or pending[0] <= time.monotonic():
        raise SafeExtractionFailure("post_unavailable", "Refresh the comments first.")
    # No synthesized continuations and no unrelated page extraction.
    options = _options(_SafeLogger(capture_access_failure=True))
    options.update(getcomments=True, socket_timeout=4, retries=0, extractor_retries=0)
    options.setdefault("extractor_args", {}).setdefault("youtube", {}).update(
        max_comments=["8", "0", "8", "0", "2"])
    with ydl_factory(options) as ydl:
        from yt_dlp.extractor.youtube import YoutubeIE
        reader = YoutubeIE(ydl)
        reader.initialize()
        root = {"continuations": [{"nextContinuationData": {"continuation": pending[1]}}]}
        entries = reader._comment_entries(root, {}, video_id, parent=parent, depth=2)
        rows = list(itertools.islice(entries, 8))
        _checkpoint()
    return {"id": video_id, "parent": parent, "comments": _watch_comments(rows, 8, reply_to=parent)}


def _expire_watch_discussion() -> None:
    now = time.monotonic()
    for key, (expiry, _, _) in tuple(_watch_discussion.items()):
        if expiry <= now:
            del _watch_discussion[key]
    while _watch_reply_links and next(iter(_watch_reply_links.values()))[0] <= now:
        _watch_reply_links.popitem(last=False)
    while _watch_top_links and next(iter(_watch_top_links.values()))[0] <= now:
        _watch_top_links.popitem(last=False)


def _watch_summary(raw: dict, video: dict) -> dict:
    return {
        "video": video, "likes": _watch_count(raw.get("like_count")),
        "commentCount": _watch_count(raw.get("comment_count")),
        "description": _watch_text(raw.get("description"), 15_000),
        "chapters": _sanitize_chapters(raw.get("chapters"))[:500],
        "comments": [], "commentsAvailable": False,
    }


def _watch_video_client(options: dict[str, Any]) -> YoutubeDL:
    # The video reader registers exactly one request-local YouTube
    # extractor. Skip building and filtering the registry of every site.
    return YoutubeDL(options, auto_init=False)


def _watch_media_request(request: dict[str, Any]) -> tuple[str, str, bool]:
    video_id = request.get("id")
    language = request.get("language", "en")
    full_catalog = request.get("fullCatalog", False)
    if (set(request) - {"action", "id", "language", "fullCatalog"} or not isinstance(full_catalog, bool)
            or not isinstance(video_id, str) or not _VIDEO_ID.fullmatch(video_id)
            or not isinstance(language, str) or not re.fullmatch("[a-z]{2,3}", language)):
        raise SafeExtractionFailure("invalid_request", "Choose a YouTube video.")
    _watch_check_tls()
    _checkpoint()
    return video_id, language, full_catalog


def _watch_media_allowed(raw: dict, video_id: str) -> bool:
    if not isinstance(raw, dict) or raw.get("id") != video_id or raw.get("_type", "video") != "video":
        raise SafeExtractionFailure("verification_mismatch", "This stream did not match the selected video.")
    return (raw.get("age_limit") in (None, 0) and not raw.get("is_live") and not raw.get("has_drm")
            and raw.get("live_status") not in ("is_upcoming", "post_live", "is_live")
            and raw.get("entries") is None and not _watch_has_bound_request(raw))


def watch_caption(request: dict[str, Any], *, ydl_factory: Callable = _watch_video_client) -> dict[str, object]:
    """Resolve one public link only when native playback needs a separate track."""
    video_id, language, full_catalog = _watch_media_request(request)
    logger = _SafeLogger(capture_access_failure=True)
    options = _options(logger)
    options.update(socket_timeout=5, retries=0, extractor_retries=0, getcomments=False, ignore_no_formats_error=True)
    youtube = options.setdefault("extractor_args", {}).setdefault("youtube", {})
    youtube["skip"] = ["dash", "hls", "translated_subs"]
    if full_catalog:
        youtube.pop("player_client", None)
    else:
        youtube["player_client"] = ["visionos"]
    with ydl_factory(options) as ydl:
        _watch_artwork(ydl, search=False, caption_only=True)
        raw = ydl.extract_info(f"https://www.youtube.com/watch?v={video_id}", download=False, process=False)
    _checkpoint()
    if logger.access_failure is not None:
        raise logger.access_failure
    if not _watch_media_allowed(raw, video_id) or raw.get("availability") not in ("public", "unlisted"):
        return {"id": video_id}
    return {"id": video_id, "url": _watch_caption(raw, video_id, language)}


def watch_stream(
    request: dict[str, Any], *, ydl_factory: Callable = _watch_video_client, emit_event: Callable | None = None,
) -> dict[str, object]:
    """Ephemeral playback only. Never include transport in the video page or history."""
    video_id, language, full_catalog = _watch_media_request(request)
    with _watch_handoff_lock:
        _expire_watch_discussion()
        _watch_discussion.pop(video_id, None)
    discussion = []
    related = []
    logger = _SafeLogger(capture_access_failure=True)
    options = _options(logger)
    options.update(socket_timeout=8, extractor_retries=0, getcomments=False)
    # Start with the native HLS client. The player can expand an eligible
    # public result once to try another route from the normal guest catalog.
    youtube = options.setdefault("extractor_args", {}).setdefault("youtube", {})
    if full_catalog:
        youtube.pop("player_client", None)
        youtube["skip"] = ["translated_subs"]
    else:
        youtube.update(player_client=["visionos"], skip=["dash", "translated_subs"])
    caption_hints = set()
    with ydl_factory(options) as ydl:
        pictures = _watch_artwork(ydl, search=False, discussion=discussion, related=(video_id, related),
                                  emit_event=emit_event, caption_hints=caption_hints)
        # Normal processing validates availability and fills in the transport
        # protocol for progressive streams before we inspect the formats.
        raw = ydl.extract_info(f"https://www.youtube.com/watch?v={video_id}", download=False)
    _checkpoint()
    empty = {"id": video_id, "sources": []}
    if not _watch_media_allowed(raw, video_id):
        return empty
    if raw.get("availability") not in ("public", "unlisted"):
        # A partial player response can include dozens of formats with no
        # visibility information. Return none of them. Only a fresh response
        # to the same quick request can independently establish availability.
        rows = raw.get("formats")
        if logger.access_failure is not None:
            raise logger.access_failure
        if (raw.get("availability") is None and not full_catalog and not logger.error_count
                and raw.get("playable_in_embed") is not False
                and isinstance(rows, (list, tuple)) and 0 < len(rows) <= _MAX_FORMATS
                and all(isinstance(row, dict) and row.get("has_drm") in (None, False)
                        and not _watch_has_bound_request(row) for row in rows)):
            raise SafeExtractionFailure("incomplete_availability", "YouTube returned incomplete video details.", True)
        return empty
    # The iframe flag governs the web player. Only accept independently
    # supplied, validated native media from this response. No second lookup
    # in response to a denied embed or an access restriction.
    no_embed = raw.get("playable_in_embed") is False
    formats = raw.get("formats")
    if not isinstance(formats, (list, tuple)) or len(formats) > _MAX_FORMATS:
        if no_embed:
            raise SafeExtractionFailure("embedding_disabled", "Open this video on YouTube.")
        return empty
    formats = [row for row in formats if isinstance(row, dict)]
    sources = _watch_adaptive_sources(formats)
    public_catalog = raw.get("availability") == "public" and bool(formats)
    for item in formats:
        bound_request = _watch_has_bound_request(item)
        protected = item.get("has_drm") not in (None, False)
        if protected or bound_request:
            public_catalog = False
            continue
        if (item.get("protocol") not in ("https", "m3u8", "m3u8_native")
                or not str(item.get("vcodec", "")).lower().startswith(("avc1", "h264", "hvc1", "hev1"))
                or not str(item.get("acodec", "")).lower().startswith(("mp4a", "aac"))
                or item.get("ext") != "mp4" or item.get("preference") == -10 or item.get("is_from_start")
                or any(item.get(key) is not None for key in ("fragments", "fragment_base_url", "hls_aes",
                    "impersonate", "extra_param_to_segment_url", "extra_param_to_key_url", "hls_media_playlist_data"))):
            continue
        height = _watch_resolution(item)
        if not height:
            continue
        try:
            url = _resolved_media_url(item.get("url"))
            deadline = _availability_deadline(item.get("available_at"))
        except SafeExtractionFailure:
            continue
        sources.append({"url": url, "height": height, "hls": item["protocol"] != "https", "availableAt": deadline})
    now = time.time()
    def availability(item):
        return max(now, item.get("availableAt") or 0)

    # A permitted stream that can play immediately takes precedence over
    # a higher-resolution route whose not-before time is still in the future.
    sources.sort(key=lambda item: (availability(item), -item["height"]))
    # Carry a different transport when possible, or a distinct rendition
    # from the same response. A repeated URL cannot rescue a failed start.
    selected = sources[:1]
    if selected:
        first = selected[0]
        others = [item for item in sources[1:] if item["url"] != first["url"]]
        if others:
            selected.append(min(others, key=lambda item: (availability(item), item["hls"] == first["hls"])))
    if raw.get("availability") == "public" and (len(selected) < 2 or availability(selected[1]) > now):
        # Both catalogs prefer a ready HLS master or combined file. A pair
        # from this same response needs two header reads before it can play.
        pair = _watch_separate_source(formats, video_id, language)
        if pair and all(item["url"] not in (pair["url"], pair["audioURL"]) for item in selected):
            selected = sorted([*selected, pair], key=availability)[:2]
    if no_embed:
        if not selected:
            raise SafeExtractionFailure("embedding_disabled", "Open this video on YouTube.")
        public_catalog = False
        for source in selected:
            source["allowsEmbedding"] = False
    if video_id in caption_hints:
        for source in selected:
            source["captionHint"] = {"id": video_id, "catalog": "full" if full_catalog else "quick"}
    result = {"id": video_id, "sources": selected}
    if public_catalog and not full_catalog:
        result["canExpand" if selected else "retryable"] = True
    if (selected or public_catalog) and (video := _watch_video(raw, pictures)):
        try:
            summary = _watch_summary(raw, video)
        except SafeExtractionFailure:
            summary = None
        if summary is not None and len(json.dumps(summary)) <= 256 * 1024:
            result["summary"] = summary
            if discussion:
                # Match Flow's rolling player window. Entries are size-bounded
                # and can never contain an entire watch page.
                with _watch_handoff_lock:
                    while len(_watch_discussion) >= 36:
                        del _watch_discussion[next(iter(_watch_discussion))]
                    _watch_discussion[video_id] = (time.monotonic() + 120, summary, discussion)
    if related and selected and public_catalog and not _watch_related_blocked(raw):
        _watch_fit_related(result, related)
    return result


def watch_details(
    request: dict[str, Any], *, ydl_factory: Callable = _watch_video_client,
) -> dict[str, object]:
    """Bounded public video page. No cookies, file output, media download or persisted comments."""
    video_id = request.get("id")
    sort = request.get("sort", "top")
    expanded = request.get("expanded", False)
    offline = "topCount" in request or "replyCount" in request
    parents, replies = request.get("topCount"), request.get("replyCount")
    if offline and (sort != "top" or expanded or type(parents) is not int or type(replies) is not int
                    or ((parents, replies) != (35, 5)
                        and (parents not in (0, 10, 25, 50, 100) or replies not in (0, 1, 3, 5)))):
        raise SafeExtractionFailure("invalid_request", "Choose a supported offline discussion size.")
    prefetch = request.get("prefetch", False)
    first = request.get("firstPage", prefetch)
    if "replyTo" in request or "afterTop" in request:
        key = "replyTo" if "replyTo" in request else "afterTop"
        parent = request[key]
        if (set(request) - {"action", "id", key} or not isinstance(video_id, str)
                or not _VIDEO_ID.fullmatch(video_id) or not isinstance(parent, str)
                or not re.fullmatch(r"[a-zA-Z0-9_.\-]{1,200}", parent)):
            raise SafeExtractionFailure("invalid_request", "Choose a comment on this video.")
        _watch_check_tls()
        _checkpoint()
        if key == "afterTop":
            return _watch_more_top(video_id, parent, ydl_factory)
        return _watch_replies(video_id, parent, ydl_factory)
    if (type(prefetch) is not bool or (prefetch and (not first or sort != "top"))
            or type(first) is not bool or (first and (offline or expanded))
            or set(request) - {"action", "id", "sort", "expanded", "topCount", "replyCount", "prefetch", "firstPage"}
            or not isinstance(video_id, str)
            or not _VIDEO_ID.fullmatch(video_id) or sort not in ("top", "new") or type(expanded) is not bool):
        raise SafeExtractionFailure("invalid_request", "Choose a YouTube video.")
    _watch_check_tls()
    _checkpoint()
    limit = parents * (1 + replies) if offline else (60 if expanded else 24)
    limits = ([limit, parents, parents * replies, replies, 2 if replies else 1] if offline
              else [limit, limit * 2 // 3, limit // 3, 3, 2])
    options = _options(_SafeLogger(capture_access_failure=True))
    options.update(getcomments=limit > 0, ignore_no_formats_error=True, socket_timeout=10)
    reply_links = {} if first or expanded else None
    next_top = [] if first and sort == "top" else None
    if reply_links is not None:
        # yt-dlp yields each root just before its reply link. Read one
        # extra yield to collect the last link and still cap visible rows.
        limit = (24 if next_top is not None else 16) if first else 60
        limits = [limit + 1, limit, 8, 3, 2]
        options.update(socket_timeout=4, retries=0, extractor_retries=0)
    options.setdefault("extractor_args", {}).setdefault("youtube", {}).update(
        comment_sort=[sort], max_comments=[str(value) for value in limits],
        skip=["hls", "dash", "translated_subs"])
    with _watch_handoff_lock:
        _expire_watch_discussion()
        # A swipe can cancel a prediction after the public comment request
        # has left the device. Keep the same bounded section for a manual
        # retry, a sort change or a quick swipe back. Never extend its TTL.
        # Saving an offline copy must leave the active player's handoff intact.
        pending = (_watch_discussion.get(video_id) if reply_links is not None or offline
                   else _watch_discussion.pop(video_id, None))
    if prefetch:
        # Never start a second page extraction for a prediction. Only use
        # the public context captured by this exact stream lookup.
        if not pending or pending[1]["video"]["id"] != video_id:
            raise SafeExtractionFailure("post_unavailable", "No prepared discussion.")
        options.update(socket_timeout=2, retries=0, extractor_retries=0)
    with ydl_factory(options) as ydl:
        if pending and pending[0] > time.monotonic() and pending[1]["video"]["id"] == video_id:
            if not limit:
                return pending[1]
            from yt_dlp.extractor.youtube import YoutubeIE
            try:
                extractor = _watch_reader(YoutubeIE, reply_links, next_top)(ydl)
                extractor.initialize()
                # Use yt-dlp's normal comment reader with the new guest context.
                read = extractor.extract_comments({}, video_id, pending[2], None)
                rows = read().get("comments") if read else None
                _checkpoint()
                if isinstance(rows, list) and rows:
                    return _watch_thread_page(pending[1], rows, limit, reply_links, next_top)
            except (DownloadError, ExtractorError, AttributeError, TypeError):
                # Older or updated extractors may need a fresh page.
                _checkpoint()
        if prefetch or (reply_links is not None and pending):
            # A blocked/empty discussion must not trigger a second extraction.
            return pending[1]
        pictures = _watch_artwork(ydl, search=False, reply_links=reply_links, next_top=next_top)
        raw = ydl.extract_info(f"https://www.youtube.com/watch?v={video_id}", download=False, process=False)
        if (not isinstance(raw, dict) or raw.get("id") != video_id or raw.get("_type", "video") != "video"
                or raw.get("entries") is not None or not (video := _watch_video(raw, pictures))):
            raise SafeExtractionFailure("verification_mismatch", "The selected video is unavailable.")
        # The post-extractor replaces comment_count with the number fetched.
        # Preserve the channel's reported total before requesting the bounded sample.
        summary = _watch_summary(raw, video)
        _checkpoint()
        if not limit:
            return summary
        try:
            info = ydl.process_ie_result(raw, download=False)
        except (DownloadError, ExtractorError):
            info = None
        _checkpoint()
    if info is not None and info.get("id") != video_id:
        raise SafeExtractionFailure("verification_mismatch", "The comments did not match the selected video.")
    comments = (info or {}).get("comments")
    return _watch_thread_page(summary, comments, limit, reply_links, next_top)


def extract_playlist(
    request: dict[str, Any],
    *,
    ydl_factory: Callable[[dict[str, object]], object] = YoutubeDL,
    emit_event: Callable[..., None] | None = None,
) -> dict[str, object]:
    """Extract a bounded flat playlist inventory without media downloads."""

    if request.get("download", False) is not False:
        raise SafeExtractionFailure(
            "downloads_disabled",
            "This bridge action performs playlist analysis only.",
        )
    maximum_entries = request.get("maximum_entries", 100)
    if (
        isinstance(maximum_entries, bool)
        or not isinstance(maximum_entries, int)
        or not 1 <= maximum_entries <= _MAX_PLAYLIST_ENTRIES
    ):
        raise SafeExtractionFailure(
            "invalid_playlist_limit",
            "The playlist item limit must be between 1 and 500.",
        )
    detailed = request.get("detailed_entries", False)
    if not isinstance(detailed, bool):
        raise SafeExtractionFailure("invalid_request", "Detailed collection analysis must be a boolean.")
    intent = _normalize_youtube_playlist_url(request.get("url"))
    if (
        ytdlp_dependencies.certifi is None
        or ytdlp_dependencies.certifi.where() != certifi.where()
        or not os.path.isfile(certifi.where())
    ):
        raise SafeExtractionFailure(
            "tls_configuration_failed",
            "The bundled TLS certificate store is unavailable.",
        )

    logger = _SafeLogger(capture_access_failure=True)
    _checkpoint()
    if emit_event is not None:
        emit_event(
            "progress",
            stage="extracting_playlist",
            completed=0,
            total=1,
        )
    options = _playlist_options(
        logger,
        maximum_entries=maximum_entries,
    )
    if detailed:
        options["extract_flat"] = False
    with illucet_accounts.downloader(request, ydl_factory, options) as ydl:
        info = ydl.extract_info(intent.extraction_url, download=False)
    if info is None and logger.access_failure is not None:
        raise logger.access_failure
    _checkpoint()
    analysis = _sanitize_playlist(
        info,
        intent=intent,
        maximum_entries=maximum_entries,
    )
    _checkpoint()
    if emit_event is not None:
        emit_event(
            "progress",
            stage="extracting_playlist",
            completed=1,
            total=1,
        )
    return analysis


def extract_metadata(
    request: dict[str, Any],
    *,
    ydl_factory: Callable[[dict[str, object]], object] = YoutubeDL,
    emit_event: Callable[..., None] | None = None,
) -> dict[str, object]:
    """Extract one video's metadata without downloading any media bytes."""

    if request.get("download", False) is not False:
        raise SafeExtractionFailure(
            "downloads_disabled",
            "This bridge action performs metadata extraction only.",
        )
    normalized_url = _normalize_youtube_url(request.get("url"))
    _checkpoint()
    recent = _recent_entry(normalized_url, request)
    if request.get("reuse_recent_extraction") is True and recent is not None:
        result = json.loads(recent[2])["extraction"]
        result["reuse_token"] = recent[1]
        return result
    # Explicit analysis and retry preparation invalidate the older handoff even
    # if the subsequent extraction fails.
    _recent_extractions.pop(_recent_key(normalized_url), None)
    if (
        ytdlp_dependencies.certifi is None
        or ytdlp_dependencies.certifi.where() != certifi.where()
        or not os.path.isfile(certifi.where())
    ):
        raise SafeExtractionFailure(
            "tls_configuration_failed",
            "The bundled TLS certificate store is unavailable.",
        )
    logger = _SafeLogger()
    diagnostics_token = (
        illucet_ytdlp_provider.begin_extraction_diagnostics()
    )
    diagnostics: dict[str, object]
    try:
        _checkpoint()
        if emit_event is not None:
            emit_event(
                "progress",
                stage="extracting_metadata",
                completed=0,
                total=1,
            )
        options = _options(logger)
        with illucet_accounts.downloader(request, ydl_factory, options) as ydl:
            info = ydl.extract_info(normalized_url, download=False)
        _checkpoint()
        metadata = sanitize_metadata(
            info,
            normalized_input_url=normalized_url,
        )
        _checkpoint()
    finally:
        diagnostics = (
            illucet_ytdlp_provider.finish_extraction_diagnostics(
                diagnostics_token
            )
        )

    contract = illucet_ytdlp_provider.contract_details()
    format_inventory_json = json.dumps(
        metadata["formats"],
        ensure_ascii=False,
        separators=(",", ":"),
        sort_keys=True,
    ).encode("utf-8")
    provider_evidence = {
        **contract,
        **diagnostics,
        "external_js_runtimes_enabled": False,
        "remote_components_enabled": False,
        "format_count": len(metadata["formats"]),
        "format_inventory_sha256": hashlib.sha256(
            format_inventory_json
        ).hexdigest(),
        "warning_count": logger.warning_count,
        "error_count": logger.error_count,
    }
    if emit_event is not None:
        emit_event(
            "progress",
            stage="extracting_metadata",
            completed=1,
            total=1,
        )
    result = {
        "metadata": metadata,
        "provider_evidence": provider_evidence,
    }
    _remember_extraction(normalized_url, request, info, result)
    return result


def _resolved_media_url(value: object) -> str:
    raw_url = _bounded_text(value, maximum=16_384, required=True)
    assert raw_url is not None
    try:
        parsed = urlsplit(raw_url)
        port = parsed.port
    except (TypeError, ValueError):
        raise SafeExtractionFailure(
            "invalid_stream_url",
            "The extractor returned an invalid media URL.",
            True,
        ) from None
    host = (parsed.hostname or "").rstrip(".").lower()
    if (
        parsed.scheme.lower() != "https"
        or parsed.username is not None
        or parsed.password is not None
        or port not in {None, 443}
        or not any(host.endswith(suffix) for suffix in _MEDIA_HOST_SUFFIXES)
    ):
        raise SafeExtractionFailure(
            "unsupported_stream_host",
            "The selected stream uses an unsupported delivery host.",
            True,
        )
    return raw_url


def _resolved_headers(value: object) -> dict[str, str]:
    if not isinstance(value, dict):
        return {}
    headers: dict[str, str] = {}
    for raw_name, raw_value in value.items():
        if not isinstance(raw_name, str) or not isinstance(raw_value, str):
            continue
        name = raw_name.strip()
        lowered = name.lower()
        if (
            lowered not in _ALLOWED_STREAM_HEADERS
            or (lowered == "sec-fetch-mode" and raw_value != "navigate")
            or len(name) > 64
            or len(raw_value) > 1_024
            or "\r" in raw_value
            or "\n" in raw_value
        ):
            continue
        headers[name] = raw_value
    return headers


def _http_chunk_size_hint(value: object) -> int | None:
    """Project only yt-dlp's bounded, typed HTTP chunk-size hint."""

    if not isinstance(value, dict):
        return None
    hint = value.get("http_chunk_size")
    if (
        isinstance(hint, bool)
        or not isinstance(hint, int)
        or not 1 <= hint <= _MAX_HTTP_CHUNK_SIZE_BYTES
    ):
        return None
    return hint


def _availability_deadline(value: object) -> int | float | None:
    """Preserve yt-dlp's absolute not-before time; never invent a delay."""
    if value is None:
        return None
    if (
        isinstance(value, bool)
        or not isinstance(value, (int, float))
        or value < 0
        or value > time.time() + _MAX_STREAM_AVAILABILITY_WAIT_SECONDS
        or not math.isfinite(value)
    ):
        raise SafeExtractionFailure(
            "invalid_stream_availability",
            "The selected stream has an invalid availability time.",
        )
    return value


def _resolved_fragment_headers(value: object) -> dict[str, str]:
    """Accept only a complete allowlisted fragment-header dictionary."""

    if value is None:
        return {}
    if not isinstance(value, dict) or len(value) > len(_ALLOWED_STREAM_HEADERS):
        raise SafeExtractionFailure(
            "invalid_fragment_headers",
            "The selected DASH format uses unsupported request headers.",
        )
    headers = _resolved_headers(value)
    if (
        len(headers) != len(value)
        or len({name.lower() for name in headers}) != len(headers)
    ):
        raise SafeExtractionFailure(
            "invalid_fragment_headers",
            "The selected DASH format uses unsupported request headers.",
        )
    return headers


def _resolved_hls_headers(value: object) -> dict[str, str]:
    """Accept only a complete allowlisted HLS request-header dictionary."""

    if value is None:
        return {}
    if not isinstance(value, dict) or len(value) > len(_ALLOWED_STREAM_HEADERS):
        raise SafeExtractionFailure(
            "invalid_hls_headers",
            "The selected HLS format uses unsupported request headers.",
        )
    headers = _resolved_headers(value)
    if (
        len(headers) != len(value)
        or len({name.lower() for name in headers}) != len(headers)
    ):
        raise SafeExtractionFailure(
            "invalid_hls_headers",
            "The selected HLS format uses unsupported request headers.",
        )
    return headers


def _resolved_dash_fragment_url(
    value: object,
    *,
    fragment_base_url: object,
) -> str:
    if not isinstance(value, dict):
        raise SafeExtractionFailure(
            "malformed_fragment_plan",
            "The selected DASH fragment plan is malformed.",
        )
    if any(
        field in value
        for field in (
            "index",
            "frag_index",
            "fragment_index",
            "http_headers",
            "headers",
            "cookie",
            "cookies",
        )
    ):
        raise SafeExtractionFailure(
            "ambiguous_fragment_order",
            "The selected DASH fragment order is ambiguous.",
        )

    raw_url = value.get("url")
    raw_path = value.get("path")
    if raw_url is not None and raw_path is not None:
        raise SafeExtractionFailure(
            "ambiguous_fragment_transport",
            "The selected DASH fragment transport is ambiguous.",
        )
    if raw_url is not None:
        if not isinstance(raw_url, str) or not raw_url:
            raise SafeExtractionFailure(
                "malformed_fragment_plan",
                "The selected DASH fragment plan is malformed.",
            )
        return _resolved_media_url(raw_url)

    if not isinstance(raw_path, str) or not raw_path:
        raise SafeExtractionFailure(
            "malformed_fragment_plan",
            "The selected DASH fragment plan is malformed.",
        )
    path_parts = urlsplit(raw_path)
    if path_parts.scheme or path_parts.netloc or raw_path.startswith("/"):
        raise SafeExtractionFailure(
            "ambiguous_fragment_transport",
            "The selected DASH fragment transport is ambiguous.",
        )
    base_url = _resolved_media_url(fragment_base_url)
    return _resolved_media_url(urljoin(base_url, raw_path))


def _resolved_dash_exact_bytes(value: object) -> int | None:
    """Project only yt-dlp's documented exact integer byte counts."""

    if value is None:
        return None
    if (
        isinstance(value, bool)
        or not isinstance(value, int)
        or value < 0
        or value > 9_223_372_036_854_775_807
    ):
        raise SafeExtractionFailure(
            "invalid_fragment_integrity_metadata",
            "The selected DASH format contains invalid exact byte-count metadata.",
        )
    return value


def _resolved_dash_extension(value: object) -> str:
    """Project only container extensions supported by the native probe."""

    extension = _bounded_text(value, maximum=32)
    if extension is None:
        raise SafeExtractionFailure(
            "unsupported_dash_container",
            "The selected DASH format has no trustworthy container extension.",
        )
    normalized = extension.lower()
    if normalized not in {"m4a", "mp4", "webm"}:
        raise SafeExtractionFailure(
            "unsupported_dash_container",
            "The selected DASH format container is unsupported.",
        )
    return normalized


def _resolved_hls_extension(value: object) -> str:
    """Project only exact HLS extensions accepted by native media handling."""

    extension = _bounded_text(value, maximum=32)
    if extension is None:
        raise SafeExtractionFailure(
            "unsupported_hls_container",
            "The selected HLS format has no trustworthy container extension.",
        )
    normalized = extension.lower()
    if normalized not in {"m4a", "mp4", "webm"}:
        raise SafeExtractionFailure(
            "unsupported_hls_container",
            "The selected HLS format container is unsupported.",
        )
    return normalized


def _resolved_dash_fragment(
    position: int,
    value: object,
    *,
    fragment_base_url: object,
) -> dict[str, object]:
    URL = _resolved_dash_fragment_url(
        value,
        fragment_base_url=fragment_base_url,
    )
    if not isinstance(value, dict):
        raise SafeExtractionFailure(
            "malformed_fragment_plan",
            "The selected DASH fragment plan is malformed.",
        )
    return {
        "position": position,
        "url": URL,
        "expected_bytes": _resolved_dash_exact_bytes(
            value.get("filesize")
        ),
    }


def _require_completed_fragment_source(info: dict[str, Any], code: str) -> None:
    # yt-dlp distinguishes processed replays (was_live) from post-live DVR
    # that may still grow. Only the former can use our finite VOD paths.
    is_live = info.get("is_live")
    if (
        (is_live is not None and is_live is not False)
        or info.get("live_status") not in (None, "not_live", "was_live")
    ):
        raise SafeExtractionFailure(
            code,
            "Active, upcoming, and still-processing streams are not supported.",
        )


def resolve_dash_fragment_plan(
    request: dict[str, Any],
    *,
    ydl_factory: Callable[[dict[str, object]], object] = YoutubeDL,
    emit_event: Callable[..., None] | None = None,
) -> dict[str, object]:
    """Resolve one exact bounded non-live DASH format in source order."""

    if request.get("download", False) is not False:
        raise SafeExtractionFailure(
            "downloads_disabled",
            "This bridge action resolves DASH fragments only.",
        )
    normalized_url = _normalize_youtube_url(request.get("url"))
    format_id = request.get("format_id")
    if (
        not isinstance(format_id, str)
        or not format_id
        or len(format_id) > 256
    ):
        raise SafeExtractionFailure(
            "invalid_format_selection",
            "Choose one exact DASH format ID.",
        )

    logger = _SafeLogger()
    if emit_event is not None:
        emit_event(
            "progress",
            stage="resolving_dash_fragments",
            completed=0,
            total=1,
        )
    with illucet_accounts.downloader(request, ydl_factory, _options(logger)) as ydl:
        info = ydl.extract_info(normalized_url, download=False)
    _checkpoint()
    if not isinstance(info, dict):
        raise SafeExtractionFailure(
            "invalid_metadata",
            "The extractor did not return a media record.",
        )

    video_id = _bounded_text(info.get("id"), maximum=256, required=True)
    if video_id is None or not _VIDEO_ID.fullmatch(video_id):
        raise SafeExtractionFailure(
            "verification_mismatch",
            "The stream identity could not be verified.",
        )
    input_video_id = normalized_url.rsplit("/", 1)[-1]
    if "watch?v=" in normalized_url:
        input_video_id = normalized_url.rsplit("=", 1)[-1]
    if input_video_id != video_id:
        raise SafeExtractionFailure(
            "verification_mismatch",
            "The resolved stream identity does not match the requested URL.",
        )
    _require_completed_fragment_source(info, "unsupported_live_fragment_plan")

    raw_formats = info.get("formats")
    if not isinstance(raw_formats, (list, tuple)):
        raise SafeExtractionFailure(
            "no_compatible_format",
            "No usable media formats were returned.",
            True,
        )
    if len(raw_formats) > _MAX_FORMATS:
        raise SafeExtractionFailure(
            "metadata_too_large",
            "The format list exceeds Illucet's safety limit.",
        )
    matches = [
        raw_format
        for raw_format in raw_formats
        if isinstance(raw_format, dict)
        and raw_format.get("format_id") == format_id
    ]
    if len(matches) != 1:
        raise SafeExtractionFailure(
            "ambiguous_format_selection"
            if matches
            else "format_expired_or_unavailable",
            "The exact selected DASH format is unavailable or ambiguous.",
            not matches,
        )
    raw_format = matches[0]
    if raw_format.get("has_drm") not in (None, False):
        raise SafeExtractionFailure(
            "drm_format_unsupported",
            "DRM-protected DASH formats are not supported.",
        )
    if raw_format.get("is_from_start") not in (None, False):
        raise SafeExtractionFailure(
            "unsupported_live_fragment_plan",
            "Live-from-start DASH fragment plans are not supported.",
        )

    protocol = _bounded_text(raw_format.get("protocol"), maximum=64)
    if protocol != "http_dash_segments" or _source_type(protocol) != "dash":
        raise SafeExtractionFailure(
            "unsupported_stream_protocol",
            "The selected format is not an exact supported DASH fragment plan.",
        )
    if info.get("extra_param_to_segment_url") not in (None, "") or raw_format.get(
        "extra_param_to_segment_url"
    ) not in (None, ""):
        raise SafeExtractionFailure(
            "unsupported_fragment_transport",
            "The selected DASH format requires unsupported fragment transport parameters.",
        )

    if "account_cookies" in request:
        illucet_accounts.validate_media_transport(raw_format)
    raw_fragments = raw_format.get("fragments")
    if isinstance(raw_fragments, (str, bytes, bytearray)) or not isinstance(
        raw_fragments,
        Sequence,
    ):
        raise SafeExtractionFailure(
            "fragment_order_unavailable",
            "The selected DASH format does not expose a trustworthy fragment order.",
        )
    bounded_fragments = list(
        itertools.islice(raw_fragments, _MAX_DASH_FRAGMENTS + 1)
    )
    if not bounded_fragments:
        raise SafeExtractionFailure(
            "empty_fragment_plan",
            "The selected DASH format contains no fragments.",
        )
    if len(bounded_fragments) > _MAX_DASH_FRAGMENTS:
        raise SafeExtractionFailure(
            "fragment_plan_too_large",
            "The selected DASH fragment plan exceeds Illucet's safety limit.",
        )

    fragments = [
        _resolved_dash_fragment(
            position,
            fragment,
            fragment_base_url=raw_format.get("fragment_base_url"),
        )
        for position, fragment in enumerate(bounded_fragments)
    ]
    video_codec = _codec(raw_format.get("vcodec"))
    audio_codec = _codec(raw_format.get("acodec"))
    if video_codec is None and audio_codec is None:
        raise SafeExtractionFailure(
            "no_compatible_format",
            "The selected DASH format contains no media stream.",
        )
    plan: dict[str, object] = {
        "video_id": video_id,
        "format_id": format_id,
        "protocol": protocol,
        "source_type": "dash",
        "extension": _resolved_dash_extension(raw_format.get("ext")),
        "has_video": video_codec is not None,
        "has_audio": audio_codec is not None,
        "expected_bytes": _resolved_dash_exact_bytes(
            raw_format.get("filesize")
        ),
        "http_headers": _resolved_fragment_headers(
            raw_format.get("http_headers")
        ),
        "fragment_count": len(fragments),
        "fragments": fragments,
    }
    if (deadline := _availability_deadline(raw_format.get("available_at"))) is not None:
        plan["available_at"] = deadline
    if len(
        json.dumps(
            plan,
            ensure_ascii=False,
            separators=(",", ":"),
            sort_keys=True,
        ).encode("utf-8")
    ) > _MAX_OUTPUT_BYTES:
        raise SafeExtractionFailure(
            "fragment_plan_too_large",
            "The selected DASH fragment plan exceeds Illucet's safety limit.",
        )
    if emit_event is not None:
        emit_event(
            "progress",
            stage="resolving_dash_fragments",
            completed=1,
            total=1,
        )
    return plan


def resolve_hls_playlist_plan(
    request: dict[str, Any],
    *,
    ydl_factory: Callable[[dict[str, object]], object] = YoutubeDL,
    emit_event: Callable[..., None] | None = None,
) -> dict[str, object]:
    """Resolve exact HLS master/media playlist identity without fetching it."""

    if request.get("download", False) is not False:
        raise SafeExtractionFailure(
            "downloads_disabled",
            "This bridge action resolves HLS playlist identity only.",
        )
    normalized_url = _normalize_youtube_url(request.get("url"))
    format_id = request.get("format_id")
    if (
        not isinstance(format_id, str)
        or not format_id
        or len(format_id) > 256
    ):
        raise SafeExtractionFailure(
            "invalid_format_selection",
            "Choose one exact HLS format ID.",
        )

    logger = _SafeLogger()
    if emit_event is not None:
        emit_event(
            "progress",
            stage="resolving_hls_playlist",
            completed=0,
            total=1,
        )
    with illucet_accounts.downloader(request, ydl_factory, _options(logger)) as ydl:
        info = ydl.extract_info(normalized_url, download=False)
    _checkpoint()
    if not isinstance(info, dict):
        raise SafeExtractionFailure(
            "invalid_metadata",
            "The extractor did not return a media record.",
        )

    video_id = _bounded_text(info.get("id"), maximum=256, required=True)
    if video_id is None or not _VIDEO_ID.fullmatch(video_id):
        raise SafeExtractionFailure(
            "verification_mismatch",
            "The stream identity could not be verified.",
        )
    input_video_id = normalized_url.rsplit("/", 1)[-1]
    if "watch?v=" in normalized_url:
        input_video_id = normalized_url.rsplit("=", 1)[-1]
    if input_video_id != video_id:
        raise SafeExtractionFailure(
            "verification_mismatch",
            "The resolved stream identity does not match the requested URL.",
        )
    _require_completed_fragment_source(info, "unsupported_live_hls_playlist")

    raw_formats = info.get("formats")
    if not isinstance(raw_formats, (list, tuple)):
        raise SafeExtractionFailure(
            "no_compatible_format",
            "No usable media formats were returned.",
            True,
        )
    if len(raw_formats) > _MAX_FORMATS:
        raise SafeExtractionFailure(
            "metadata_too_large",
            "The format list exceeds Illucet's safety limit.",
        )
    matches = [
        raw_format
        for raw_format in raw_formats
        if isinstance(raw_format, dict)
        and raw_format.get("format_id") == format_id
    ]
    if len(matches) != 1:
        raise SafeExtractionFailure(
            "ambiguous_format_selection"
            if matches
            else "format_expired_or_unavailable",
            "The exact selected HLS format is unavailable or ambiguous.",
            not matches,
        )
    raw_format = matches[0]
    if raw_format.get("has_drm") not in (None, False):
        raise SafeExtractionFailure(
            "drm_format_unsupported",
            "DRM-protected HLS formats are not supported.",
        )
    if raw_format.get("is_from_start") not in (None, False):
        raise SafeExtractionFailure(
            "unsupported_live_hls_playlist",
            "Live-from-start HLS playlists are not supported.",
        )

    protocol = _bounded_text(raw_format.get("protocol"), maximum=64)
    if protocol not in {"m3u8", "m3u8_native"} or _source_type(protocol) != "hls":
        raise SafeExtractionFailure(
            "unsupported_stream_protocol",
            "The selected format is not an exact supported HLS playlist.",
        )
    if (
        raw_format.get("request_data") not in (None, b"", "")
        or raw_format.get("cookies") not in (None, "")
        or raw_format.get("impersonate") is not None
        or raw_format.get("hls_aes") is not None
        or raw_format.get("extra_param_to_segment_url") not in (None, "")
        or raw_format.get("extra_param_to_key_url") not in (None, "")
        or raw_format.get("hls_media_playlist_data") is not None
    ):
        raise SafeExtractionFailure(
            "unsupported_hls_transport",
            "The selected HLS format requires unsupported transport parameters.",
        )

    if "account_cookies" in request:
        illucet_accounts.validate_media_transport(raw_format)
    media_playlist_url = _resolved_media_url(raw_format.get("url"))
    raw_manifest_url = raw_format.get("manifest_url")
    manifest_url = _resolved_media_url(
        media_playlist_url if raw_manifest_url is None else raw_manifest_url
    )
    video_codec = _codec(raw_format.get("vcodec"))
    audio_codec = _codec(raw_format.get("acodec"))
    if video_codec is None and audio_codec is None:
        raise SafeExtractionFailure(
            "no_compatible_format",
            "The selected HLS format contains no media stream.",
        )
    plan: dict[str, object] = {
        "video_id": video_id,
        "format_id": format_id,
        "protocol": protocol,
        "source_type": "hls",
        "extension": _resolved_hls_extension(raw_format.get("ext")),
        "has_video": video_codec is not None,
        "has_audio": audio_codec is not None,
        "http_headers": _resolved_hls_headers(
            raw_format.get("http_headers")
        ),
        "manifest_url": manifest_url,
        "media_playlist_url": media_playlist_url,
    }
    if (deadline := _availability_deadline(raw_format.get("available_at"))) is not None:
        plan["available_at"] = deadline
    if len(
        json.dumps(
            plan,
            ensure_ascii=False,
            separators=(",", ":"),
            sort_keys=True,
        ).encode("utf-8")
    ) > _MAX_HLS_PLAN_OUTPUT_BYTES:
        raise SafeExtractionFailure(
            "hls_plan_too_large",
            "The selected HLS playlist identity exceeds Illucet's safety limit.",
        )
    if emit_event is not None:
        emit_event(
            "progress",
            stage="resolving_hls_playlist",
            completed=1,
            total=1,
        )
    return plan


def resolve_streams(
    request: dict[str, Any],
    *,
    ydl_factory: Callable[[dict[str, object]], object] = YoutubeDL,
    emit_event: Callable[..., None] | None = None,
) -> dict[str, object]:
    """Resolve exact format IDs without downloading or persisting secrets."""

    normalized_url = _normalize_youtube_url(request.get("url"))
    format_ids = request.get("format_ids")
    if (
        not isinstance(format_ids, list)
        or not 1 <= len(format_ids) <= 3
        or any(
            not isinstance(format_id, str)
            or not format_id
            or len(format_id) > 256
            for format_id in format_ids
        )
        or len(set(format_ids)) != len(format_ids)
    ):
        raise SafeExtractionFailure(
            "invalid_format_selection",
            "Choose one or more available format IDs.",
        )
    logger = _SafeLogger()
    if emit_event is not None:
        emit_event(
            "progress",
            stage="resolving_streams",
            completed=0,
            total=1,
        )
    _checkpoint()
    recent = _recent_entry(normalized_url, request)
    # Consume once. All recovery calls omit the token and must extract fresh.
    _recent_extractions.pop(_recent_key(normalized_url), None)
    info = None
    if recent is not None and request.get("reuse_token") == recent[1]:
        candidate = json.loads(recent[2])["info"]
        available = {item["format_id"] for item in candidate["formats"]}
        if set(format_ids).issubset(available):
            info = candidate
    if info is None:
        options = _options(logger)
        with illucet_accounts.downloader(request, ydl_factory, options) as ydl:
            info = ydl.extract_info(normalized_url, download=False)
    _checkpoint()
    if not isinstance(info, dict):
        raise SafeExtractionFailure(
            "invalid_metadata",
            "The extractor did not return a media record.",
        )
    video_id = _bounded_text(
        info.get("id"),
        maximum=256,
        required=True,
    )
    if video_id is None or not _VIDEO_ID.fullmatch(video_id):
        raise SafeExtractionFailure(
            "verification_mismatch",
            "The stream identity could not be verified.",
        )
    raw_formats = info.get("formats")
    if not isinstance(raw_formats, (list, tuple)):
        raise SafeExtractionFailure(
            "no_compatible_format",
            "No usable media formats were returned.",
            True,
        )
    by_id = {
        raw_format.get("format_id"): raw_format
        for raw_format in raw_formats
        if isinstance(raw_format, dict)
        and isinstance(raw_format.get("format_id"), str)
    }
    streams: list[dict[str, object]] = []
    for format_id in format_ids:
        raw_format = by_id.get(format_id)
        if not isinstance(raw_format, dict) or raw_format.get("has_drm") is True:
            raise SafeExtractionFailure(
                "format_expired_or_unavailable",
                "A selected format is no longer available. Analyze again.",
                True,
            )
        protocol = _bounded_text(raw_format.get("protocol"), maximum=64)
        source_type = _source_type(protocol)
        if source_type != "direct_http":
            raise SafeExtractionFailure(
                "unsupported_stream_protocol",
                "The selected stream requires a manifest downloader that is not available in this build.",
            )
        video_codec = _codec(raw_format.get("vcodec"))
        audio_codec = _codec(raw_format.get("acodec"))
        exact_size = _finite_number(
            raw_format.get("filesize"),
            integral=True,
        )
        approximate_size = _finite_number(
            raw_format.get("filesize_approx"),
            integral=True,
        )
        if "account_cookies" in request:
            illucet_accounts.validate_media_transport(raw_format)
        stream: dict[str, object] = {
            "format_id": format_id,
            "url": _resolved_media_url(raw_format.get("url")),
            "http_headers": _resolved_headers(
                raw_format.get("http_headers")
            ),
            "extension": _bounded_text(
                raw_format.get("ext"),
                maximum=32,
            ),
            "protocol": protocol or "https",
            "source_type": source_type,
            "has_video": video_codec is not None,
            "has_audio": audio_codec is not None,
            "expected_bytes": exact_size or approximate_size,
        }
        chunk_size = _http_chunk_size_hint(
            raw_format.get("downloader_options")
        )
        if chunk_size is not None:
            stream["http_chunk_size"] = chunk_size
        if (deadline := _availability_deadline(raw_format.get("available_at"))) is not None:
            stream["available_at"] = deadline
        streams.append(stream)
    if emit_event is not None:
        emit_event(
            "progress",
            stage="resolving_streams",
            completed=1,
            total=1,
        )
    return {
        "video_id": video_id,
        "streams": streams,
    }
