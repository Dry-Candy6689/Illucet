"""Bounded, flat guest searches. Only display metadata crosses the bridge."""

from base64 import b64encode
from urllib.parse import urlencode

from yt_dlp import YoutubeDL
from yt_dlp.extractor.youtube import YoutubeSearchURLIE

import illucet_watch_channel as channel
import illucet_ytdlp_extractor as media


# The values correspond to the filters on YouTube's public results page.
# Accept named choices only, never a caller-supplied URL, sp value or continuation.
_GROUPS = {
    "date": {"today": 2, "week": 3, "month": 4, "year": 5},
    "type": {"videos": 1, "channels": 2, "playlists": 3, "movies": 4, "shorts": 9},
    "duration": {"short": 4, "medium": 5, "long": 2},
}
_FEATURES = {
    "hd": "2001", "cc": "2801", "creative": "3001", "3d": "3801", "live": "4001",
    "purchased": "4801", "4k": "7001", "360": "7801", "location": "b80101",
    "hdr": "c80101", "vr180": "d00101",
}


def _invalid():
    return media.SafeExtractionFailure("invalid_request", "Check the search and filters.")


def _params(filters):
    if (not isinstance(filters, dict) or set(filters) - {*_GROUPS, "features", "priority"}
            or filters.get("priority", "relevance") not in ("relevance", "popularity")):
        raise _invalid()
    fields = bytearray()
    for field, (name, choices) in enumerate(_GROUPS.items(), start=1):
        if name in filters:
            key = filters[name]
            if not isinstance(key, str) or key not in choices:
                raise _invalid()
            fields.extend((field << 3, choices[key]))
    features = filters.get("features", [])
    if (not isinstance(features, list) or len(features) > len(_FEATURES)
            or not all(isinstance(f, str) and f in _FEATURES for f in features)
            or len(set(features)) != len(features)):
        raise _invalid()
    for name, value in _FEATURES.items():
        if name in features:
            fields.extend(bytes.fromhex(value))
    order = b"\x08\x03" if filters.get("priority") == "popularity" else b""
    return b64encode(order + (bytes([18, len(fields)]) + fields if fields else b"")).decode("ascii")


def _options(page, limit, source):
    media._watch_check_tls()
    media._checkpoint()
    logger = media._SafeLogger(capture_access_failure=True)
    options = media._playlist_options(logger, maximum_entries=limit)
    options.setdefault("extractor_args", {}).setdefault("youtubetab", {})["approximate_date"] = ["true"]
    options.update(allowed_extractors=[source, "youtube"], playliststart=page * limit + 1,
                   playlistend=(page + 1) * limit, ignoreerrors=False)
    return options, logger


def _creator(row):
    key = row.get("id")
    name = media._watch_text(row.get("channel") or row.get("title"), 512)
    if (not name or not isinstance(key, str) or not channel._CHANNEL.fullmatch(key)
            or key != row.get("channel_id") or row.get("ie_key") != "YoutubeTab"):
        return None
    handle = media._watch_text(row.get("uploader_id"), 360)
    image = next((art for t in row.get("thumbnails") or []
                  if isinstance(t, dict) and (art := channel._art("https:" + t["url"] if str(t.get("url")).startswith("//") else t.get("url")))), None)
    return {"id": key, "name": name, "avatarID": image,
            "handle": handle if handle and handle.startswith("@") and "/" not in handle else None,
            "followers": media._watch_count(row.get("channel_follower_count")),
            "videoCount": media._watch_count(row.get("playlist_count"))}


def results(request, *, ydl_factory=YoutubeDL):
    query, page = request.get("query"), request.get("page", 0)
    filters = request.get("filters", {})
    if (set(request) - {"action", "query", "page", "filters"} or not isinstance(query, str)
            or not query.strip() or not query.isprintable() or "://" in query or len(query.encode()) > 300
            or type(page) is not int or not 0 <= page < 5):
        raise _invalid()
    params = _params(filters)
    kind = filters.get("type")
    limit = 20
    options, logger = _options(page, limit, "youtube:search_url")
    values = {"search_query": query.strip()}
    if params:
        values["sp"] = params
    clips, lists = {}, {}

    class Search(YoutubeSearchURLIE):
        @classmethod
        def ie_key(cls):
            return YoutubeSearchURLIE.ie_key()

        # Flat yt-dlp search omits the Shorts inside a horizontal shelf.
        def _extract_entries(self, parent_renderer, continuation_list):
            media._checkpoint()
            if kind in (None, "playlists"):
                for item in channel._read_playlists(parent_renderer):
                    lists[item["id"]] = item
            if kind in (None, "shorts"):
                for model in channel._items(parent_renderer, "shortsLockupViewModel"):
                    for entry in self._rich_entries({"content": {"shortsLockupViewModel": model}}):
                        if kind == "shorts":
                            yield entry
                        elif len(clips) < 20:
                            clips[entry.get("id")] = entry
            for entry in super()._extract_entries(parent_renderer, continuation_list):
                if kind != "shorts" or "/shorts/" in (entry.get("url") or ""):
                    yield entry

    with ydl_factory(options) as ydl:
        pictures = media._watch_artwork(ydl, search=True, search_ie=Search)
        info = ydl.extract_info("https://www.youtube.com/results?" + urlencode(values), download=False)
    if not isinstance(info, dict):
        raise logger.access_failure or media.SafeExtractionFailure("search_failed", "Search is unavailable.")
    rows, _ = media._bounded_playlist_entries(info.get("entries"), maximum_entries=limit)
    videos, creators, playlists = {}, {}, {}
    for row in [*rows, *clips.values()]:
        if not isinstance(row, dict):
            continue
        if kind in (None, "channels") and (creator := _creator(row)):
            creators[creator["id"]] = creator
        elif kind in (None, "playlists") and row.get("ie_key") == "YoutubeTab":
            key = row.get("id")
            if isinstance(key, str) and channel._LIST.fullmatch(key) and (title := media._watch_text(row.get("title"), 512)):
                playlists[key] = lists.get(key) or {"id": key, "title": title}
        elif kind not in ("channels", "playlists") and (video := media._watch_video(row, pictures)):
            if kind is None or (kind == "shorts") == video["isShort"]:
                videos[video["id"]] = video
    return {"videos": list(videos.values()), "channels": list(creators.values()),
            "playlists": list(playlists.values())}


def playlist(request, *, ydl_factory=YoutubeDL):
    key = request.get("playlist")
    page = request.get("page", 0)
    if (set(request) - {"action", "playlist", "page"} or not isinstance(key, str)
            or not channel._LIST.fullmatch(key) or type(page) is not int or not 0 <= page < 5):
        raise _invalid()
    options, logger = _options(page, 30, "youtube:tab")
    options["compat_opts"].add("no-youtube-unavailable-videos")
    with ydl_factory(options) as ydl:
        info = ydl.extract_info(f"https://www.youtube.com/playlist?list={key}", download=False)
    if not isinstance(info, dict) or info.get("id") != key or info.get("_type") != "playlist":
        raise logger.access_failure or channel._unavailable()
    rows, _ = media._bounded_playlist_entries(info.get("entries"), maximum_entries=30)
    return [video for row in rows if isinstance(row, dict) and (video := media._watch_video(row))]
