"""Read a public creator page without inheriting account or download state.

Only the owner, tab, sort choice and bounded page number come from the UI.
Renderer commands offered on that page stay in the current extraction and
never become part of the reply, a later request, or a diagnostic.
"""
from __future__ import annotations

import re
from urllib.parse import urlsplit

from yt_dlp import YoutubeDL
from yt_dlp.extractor.youtube import YoutubeTabIE
from yt_dlp.utils import parse_count, traverse_obj

import illucet_ytdlp_extractor as media

_TABS = {"home": "featured", "videos": "videos", "shorts": "shorts", "playlists": "playlists",
         "posts": "posts", "about": "videos", "playlist": "playlist"}
_SORTS = {"videos": {"latest", "popular", "oldest"}, "shorts": {"latest", "popular", "oldest"},
          "playlists": {"latest", "updated"}}
_LIST = re.compile(r"PL[A-Za-z0-9_-]{8,94}")
_CHANNEL = re.compile(r"UC[A-Za-z0-9_-]{22}")


def _unavailable():
    return media.SafeExtractionFailure("invalid_metadata", "This channel page is unavailable.")


def _items(value, key):
    """Visit one known renderer type, scoped to the active tab or header."""
    if isinstance(value, dict):
        if key in value and isinstance(value[key], dict):
            yield value[key]
        else:
            for nested in value.values():
                yield from _items(nested, key)
    elif isinstance(value, list):
        for nested in value:
            yield from _items(nested, key)


def _text(value, maximum=512):
    if isinstance(value, dict):
        value = value.get("content") or value.get("simpleText") or "".join(
            r["text"] for r in value.get("runs") or [] if isinstance(r, dict) and isinstance(r.get("text"), str))
    return media._watch_text(value, maximum)


def _count(text):
    value = _text(text, 100)
    if not value:
        return None
    value = re.sub(r"\s+(thousand|million|billion)\b", lambda m: m[1][0].upper() if m[1][0].lower() != "t" else "K",
                   value, flags=re.I)
    return media._watch_count(parse_count(value))


def _art(value):
    return media._watch_avatar(value) if isinstance(value, str) and value.startswith("https://") else None


def _link(value):
    """Use an HTTPS display URL, never the tracking endpoint from the page."""
    if (not isinstance(value, str) or len(value) > 500 or not value.isascii() or not value.isprintable()
            or re.search(r"[\s\\<>]|://.*://", value) or "..." in value):
        return None
    try:
        parts = urlsplit(value if "://" in value else "https://" + value)
        if (parts.scheme != "https" or parts.username or parts.password or parts.port is not None
                or not re.fullmatch(r"(?:[a-z0-9-]{1,63}\.)+[a-z]{2,32}", parts.hostname or "")
                or (parts.query and not re.fullmatch(r"lang=[a-zA-Z-]{2,12}", parts.query))
                or parts.fragment or not re.fullmatch(r"[a-zA-Z0-9_./~%@+-]*", parts.path)):
            return None
        return f"https://{parts.hostname}{parts.path}"
    except ValueError:
        return None


def _read_header(metadata, header, tab_names):
    profile = {
        "name": _text(metadata.get("channel")) or _text(metadata.get("title")),
        "verified": metadata.get("channel_is_verified") is True,
        "description": _text(metadata.get("description"), 6000),
        "followers": media._watch_count(metadata.get("channel_follower_count")),
        "tabs": [key for key in ("home", "videos", "shorts", "playlists", "posts")
                 if _TABS[key] in tab_names or (key == "posts" and "community" in tab_names)],
    }
    if (handle := _text(metadata.get("uploader_id"), 300)) and re.fullmatch(r"@[\w.\-·]{1,80}", handle):
        profile["handle"] = handle
    for picture in metadata.get("thumbnails") or []:
        if not isinstance(picture, dict) or not (art := _art(picture.get("url"))):
            continue
        if picture.get("id") == "banner_uncropped" or picture.get("preference") == -10:
            profile["bannerID"] = art
        elif picture.get("id") == "avatar_uncropped":
            profile["avatarID"] = art
    parts = traverse_obj(header, ("metadata", "contentMetadataViewModel", "metadataRows", ..., "metadataParts", ...))
    for part in parts or []:
        value = _text(part.get("accessibilityLabel"), 160) or _text(part.get("text"), 160) or ""
        for number, unit in re.findall(r"([\d.,]+(?:\s*(?:million|thousand|billion|[KMB]))?)\s+(subscribers|videos)\b", value, re.I):
            field = "followers" if unit.lower() == "subscribers" else "videoCount"
            profile[field] = _count(number)
    attribution = traverse_obj(header, ("attribution", "attributionViewModel", {dict})) or {}
    display = _text(attribution.get("text"), 200)
    if display and _link(display.strip()):
        profile["linkLabel"] = " ".join(filter(None, (display.strip(), _text(attribution.get("suffix"), 48))))
    return profile


def _read_about(data, owner):
    about = next(_items(data, "aboutChannelViewModel"), {})
    if about.get("channelId") != owner:
        raise _unavailable()
    links = []
    for item in _items(about.get("links"), "channelExternalLinkViewModel"):
        address = _link(_text(item.get("link"), 500))
        if address:
            links.append({"name": _text(item.get("title"), 180) or urlsplit(address).hostname, "address": address})
    return {
        "links": links[:24], "country": _text(about.get("country"), 128),
        "joined": _text(about.get("joinedDateText"), 128), "views": _count(about.get("viewCountText")),
        "description": _text(about.get("description"), 8000),
    }


def _read_playlists(content):
    rows = {}
    for model in _items(content, "lockupViewModel"):
        key = model.get("contentId")
        title = _text(traverse_obj(model, ("metadata", "lockupMetadataViewModel", "title")))
        if (not isinstance(key, str) or not _LIST.fullmatch(key) or not title
                or model.get("contentType") != "LOCKUP_CONTENT_TYPE_PLAYLIST"):
            continue
        thumbnail = traverse_obj(model, ("contentImage", "collectionThumbnailViewModel", "primaryThumbnail",
                                        "thumbnailViewModel")) or {}
        cover = next((m[1] for value in traverse_obj(thumbnail, ("image", "sources", ..., "url", {str}))
                      if (m := re.match(r"https://i\.ytimg\.com/(?:vi|vi_webp)/([a-zA-Z0-9_-]{11})/", value))), None)
        count = next((_count(x.get("text")) for x in _items(thumbnail, "thumbnailBadgeViewModel")
                      if x.get("text")), None)
        rows[key] = {"id": key, "title": title, "cover": cover, "count": count}
        if len(rows) == 30:
            break
    return list(rows.values())


def _read_posts(content, owner):
    rows = {}
    for model in _items(content, "backstagePostRenderer"):
        key = model.get("postId")
        if (not isinstance(key, str) or not re.fullmatch(r"Ug[A-Za-z0-9_-]{10,98}", key)
                or traverse_obj(model, ("authorEndpoint", "browseEndpoint", "browseId")) != owner):
            continue
        text = _text(model.get("contentText"), 4000)
        attachment = model.get("backstageAttachment") or {}
        poll = attachment.get("quizRenderer") or attachment.get("pollRenderer") or {}
        choices = [s for choice in (poll.get("choices") or [])[:10]
                   if isinstance(choice, dict) and (s := _text(choice.get("text"), 300))]
        pictures = []
        for item in _items(attachment, "backstageImageRenderer"):
            sources = traverse_obj(item, ("image", "thumbnails", ..., "url"))
            if art := next((x for src in sources if (x := _art(src))), None):
                pictures.append(art)
        video = traverse_obj(attachment, ("videoRenderer", "videoId", {str}))
        if not video and text:
            video_match = re.search(r"https://(?:youtu\.be/|(?:www\.)?youtube\.com/watch\?v=)([\w-]{11})(?![\w-])", text)
            video = video_match[1] if video_match else None
        if not video or not media._VIDEO_ID.fullmatch(video):
            video = None
        if not (text or pictures or choices or video):
            continue
        rows[key] = {"id": key, "text": text or "", "age": _text(model.get("publishedTimeText"), 90),
                     "likes": _count(model.get("voteCount")), "comments": _count(model.get("commentCount")),
                     "choices": choices, "votes": _text(poll.get("totalVotes"), 80),
                     "images": pictures[:8], "video": video}
        if len(rows) == 12:
            break
    return list(rows.values())


def _creator(row):
    key = row.get("id")
    name = media._watch_text(row.get("channel") or row.get("title"), 512)
    if (not name or not isinstance(key, str) or not _CHANNEL.fullmatch(key)
            or key != row.get("channel_id") or row.get("ie_key") != "YoutubeTab"):
        return None
    handle = media._watch_text(row.get("uploader_id"), 360)
    image = next((art for t in row.get("thumbnails") or []
                  if isinstance(t, dict) and (art := media._watch_avatar(t.get("url")))), None)
    return {"id": key, "name": name, "avatarID": image,
            "handle": handle if handle and handle.startswith("@") and "/" not in handle else None,
            "followers": media._watch_count(row.get("channel_follower_count")),
            "videoCount": media._watch_count(row.get("playlist_count"))}


def _featured_channels(ie, content, owner, seen):
    """Only cards in a channel shelf, never bylines, arbitrary links or autoplay suggestions."""
    if not isinstance(content, dict) or len(seen) >= 48:
        return []
    result = []
    for layout in ("horizontalListRenderer", "expandedShelfContentsRenderer", "verticalListRenderer", "gridRenderer"):
        items = traverse_obj(content, (layout, "items", {list}))
        for item in items or []:
            if not isinstance(item, dict):
                continue
            card = item.get("gridChannelRenderer") or item.get("channelRenderer")
            if not isinstance(card, dict):
                continue
            key = card.get("channelId")
            if (not isinstance(key, str) or not _CHANNEL.fullmatch(key) or key == owner or key in seen
                    or key != traverse_obj(card, ("navigationEndpoint", "browseEndpoint", "browseId"))):
                continue
            try:
                creator = _creator(ie._extract_channel_renderer(card))
            except (AttributeError, KeyError, TypeError, ValueError):
                continue
            if not creator or creator["id"] != key:
                continue
            # Do not display a video count as subscribers when the subscriber count is hidden.
            subscribers = _text(card.get("subscriberCountText"), 120) or ""
            videos = _text(card.get("videoCountText"), 120) or ""
            if (not subscribers or subscribers.startswith("@")) and "subscriber" not in videos.lower():
                creator["followers"] = None
            result.append(creator)
            seen.add(key)
            if len(seen) >= 48:
                return result
    return result


def _home(ie, content, owner):
    feature = next(_items(content, "channelVideoPlayerRenderer"), {})
    rows, groups = [], []
    featured_ids = set()
    if feature:
        rows.append({"id": feature.get("videoId"), "title": _text(feature.get("title")),
                     "view_count": _count(feature.get("viewCountText"))})
    for shelf in _items(content, "shelfRenderer"):
        media._checkpoint()
        if len(groups) < 12 and (channels := _featured_channels(ie, shelf.get("content"), owner, featured_ids)):
            groups.append({"title": _text(shelf.get("title"), 400), "after": len(rows), "channels": channels})
        # Channel shelves can follow the last video we display. No need to fetch another page.
        if len(rows) >= 36:
            continue
        title = _text(shelf.get("title"), 140)
        for item in _items(shelf.get("content"), "lockupViewModel"):
            if len(rows) >= 36:
                break
            if item.get("contentType") != "LOCKUP_CONTENT_TYPE_VIDEO":
                continue
            if row := ie._extract_lockup_view_model(item):
                if rows and row.get("id") == rows[0].get("id"):
                    rows[0] = {**row, **rows[0]}
                    continue
                row["shelf"] = title
                rows.append(row)
    return rows, groups


def _follow(ie, item_id, data, ytcfg, query):
    media._checkpoint()
    if not query:
        raise _unavailable()
    headers = ie.generate_api_headers(
        ytcfg=ytcfg, delegated_session_id=ie._extract_delegated_session_id(ytcfg, data),
        visitor_data=ie._extract_visitor_data(data, ytcfg))
    return ie._extract_response(item_id=item_id, query=query, headers=headers, ytcfg=ytcfg)


def _sort_grid(ie, item_id, data, ytcfg, selected, order):
    grid = traverse_obj(selected, ("content", "richGridRenderer", {dict}))
    if not grid:
        raise _unavailable()
    for chip in _items(grid.get("header"), "chipViewModel"):
        if str(chip.get("text")).lower() != order:
            continue
        if chip.get("selected"):
            return
        endpoint = traverse_obj(chip, ("tapCommand", "innertubeCommand", {dict})) or {}
        response = _follow(ie, item_id, data, ytcfg, ie._extract_continuation_ep_data(endpoint))
        for reload in _items(response, "reloadContinuationItemsCommand"):
            rows = reload.get("continuationItems")
            if isinstance(rows, list) and any(isinstance(x, dict) and "richItemRenderer" in x for x in rows):
                grid["contents"] = rows
                return
    # Never present the default order under another filter's name.
    raise _unavailable()


def _channel_extractor(owner, tab, order, extra):
    class ChannelPage(YoutubeTabIE):
        @classmethod
        def ie_key(cls):
            return YoutubeTabIE.ie_key()

        def _rich_entries(self, renderer):
            for row in super()._rich_entries(renderer):
                short = traverse_obj(renderer, ("content", "shortsLockupViewModel", {dict}))
                if short and isinstance(row, dict) and row.get("view_count") is None:
                    value = traverse_obj(short, ("overlayMetadata", "secondRow", "metadataParts", 0, "text"))
                    row["view_count"] = _count(value)
                yield row

        def _extract_from_tabs(self, item_id, ytcfg, data, tabs):
            if tab == "playlist":
                return super()._extract_from_tabs(item_id, ytcfg, data, tabs)
            metadata = self._extract_metadata_from_tabs(item_id, data)
            if metadata.get("channel_id") != owner:
                raise _unavailable()
            active = self._extract_selected_tab(tabs)
            header = traverse_obj(data, ("header", "pageHeaderRenderer", "content", "pageHeaderViewModel")) or {}
            names = [self._extract_tab_id_and_name(t)[0] for t in tabs]
            extra["profile"] = _read_header(metadata, header, names)
            if tab == "about":
                command = next(_items(header, "continuationItemRenderer"), {}).get("continuationEndpoint", {})
                response = _follow(self, item_id, data, ytcfg, self._extract_continuation_ep_data(command))
                extra["about"] = _read_about(response, owner)
            elif tab == "playlists":
                if order == "updated":
                    options = next(_items(active, "sortFilterSubMenuRenderer"), {}).get("subMenuItems") or []
                    target = next((row for row in options if row.get("title") == "Last video added"), {})
                    endpoint = traverse_obj(target, ("navigationEndpoint", "browseEndpoint", {dict})) or {}
                    if endpoint.get("browseId") != owner or not isinstance(endpoint.get("params"), str):
                        raise _unavailable()
                    fresh = _follow(self, item_id, data, ytcfg, {"browseId": owner, "params": endpoint["params"]})
                    if self._extract_metadata_from_tabs(item_id, fresh).get("channel_id") != owner:
                        raise _unavailable()
                    active = self._extract_selected_tab(self._extract_tab_renderers(fresh))
                extra["playlists"] = _read_playlists(active.get("content"))
            elif tab == "posts":
                extra["posts"] = _read_posts(active.get("content"), owner)
            elif tab == "home":
                extra["featured"], extra["featuredChannels"] = _home(self, active.get("content"), owner)
            else:
                if order != "latest":
                    _sort_grid(self, item_id, data, ytcfg, active, order)
                return super()._extract_from_tabs(item_id, ytcfg, data, tabs)
            # Do not resolve, preview or follow any linked media in metadata.
            return self.playlist_result([], **metadata)

    return ChannelPage()


def watch_channel(request, *, ydl_factory=YoutubeDL):
    owner, page = request.get("channel"), request.get("page", 0)
    tab, order = request.get("tab", "videos"), request.get("sort", "latest")
    playlist = request.get("playlist")
    if (set(request) - {"action", "channel", "tab", "sort", "page", "playlist"}
            or not isinstance(owner, str) or not _CHANNEL.fullmatch(owner)
            or not isinstance(tab, str) or tab not in _TABS or not isinstance(order, str)
            or order not in _SORTS.get(tab, {"latest"})
            or type(page) is not int or not 0 <= page < 5
            or (page and tab not in ("videos", "shorts", "playlist"))
            or (tab == "playlist" and (not isinstance(playlist, str) or not _LIST.fullmatch(playlist)))
            or (tab != "playlist" and "playlist" in request)):
        raise media.SafeExtractionFailure("invalid_request", "This channel is unavailable.")
    media._watch_check_tls()
    media._checkpoint()
    logger = media._SafeLogger(capture_access_failure=True)
    limit = {"shorts": 12, "home": 36, "playlist": 30}.get(tab, 20)
    options = media._playlist_options(logger, maximum_entries=limit)
    options.setdefault("extractor_args", {}).setdefault("youtubetab", {})["approximate_date"] = ["true"]
    options["compat_opts"].add("no-youtube-unavailable-videos")
    options.update(allowed_extractors=["youtube:tab", "youtube"], playliststart=page * limit + 1,
                   playlistend=(page + 1) * limit + 1, ignoreerrors=False)
    url = (f"https://www.youtube.com/playlist?list={playlist}" if playlist else
           f"https://www.youtube.com/channel/{owner}/{_TABS[tab]}")
    extra = {}
    with ydl_factory(options) as ydl:
        if isinstance(ydl, YoutubeDL):
            ydl.add_info_extractor(_channel_extractor(owner, tab, order, extra))
        info = ydl.extract_info(url, download=False)
    if (not isinstance(info, dict) or info.get("_type") != "playlist"
            or (info.get("channel_id") or info.get("id")) != owner
            or (playlist and info.get("id") != playlist)):
        raise logger.access_failure or _unavailable()
    rows, more = media._bounded_playlist_entries(extra.pop("featured", info.get("entries")), maximum_entries=limit)
    result = []
    seen = set()
    shelves = {}
    positions = []
    for index, entry in enumerate(rows):
        if not isinstance(entry, dict):
            continue
        if tab in ("videos", "shorts"):
            if entry.get("channel_id") not in (None, owner):
                continue
            entry = dict(entry, channel_id=owner, channel=info.get("channel") or entry.get("channel"),
                         uploader_id=info.get("uploader_id") or entry.get("uploader_id"))
        video = media._watch_video(entry)
        if not video or video["id"] in seen or (tab in ("videos", "shorts") and video["isShort"] != (tab == "shorts")):
            continue
        if tab == "home" and entry.get("shelf"):
            shelves[video["id"]] = entry["shelf"]
        seen.add(video["id"])
        result.append(video)
        positions.append(index)
    for group in extra.get("featuredChannels", []):
        group["after"] = sum(index < group["after"] for index in positions)
    return {"channel": owner, "tab": tab, "sort": order, "playlist": playlist, "items": result, "shelves": shelves,
            "more": more and page < 4 and tab in ("videos", "shorts", "playlist"), **extra}
