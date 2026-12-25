#!/bin/sh
#
# Source-of-truth pins for native and Python Stage 0 dependencies.
# Keep this file data-only so Bash 3.2 and later can source it.

CPYTHON_VERSION="3.15.3"
CPYTHON_ARCHIVE="Python-3.15.3.tar.xz"
CPYTHON_URL="https://www.python.org/ftp/python/3.15.3/Python-3.15.3.tar.xz"
CPYTHON_SHA256="56662f9aa410e0477977b21dcda5f81884e5e0083c915e7259d2f4ccde4fb1a8"

YTDLP_PROFILE="nightly"
YTDLP_VERSION="2026.12.22.232701"
YTDLP_PACKAGE_VERSION="2026.12.22.232701.dev0"
YTDLP_WHEEL="yt_dlp-2026.12.22.232701.dev0-py3-none-any.whl"
YTDLP_SHA256="dedf6d52b3476a791e648bbe037a75bb6a783c1ebf97c288013d7315bcf425ae"

YTDLP_EJS_VERSION="0.9.0"
YTDLP_EJS_WHEEL="yt_dlp_ejs-0.9.0-py3-none-any.whl"
YTDLP_EJS_SHA256="26645e3c6ef8cf9fe1ecd99fbbc56c4e2571ee00d0e405bf042b8ceeed55659b"

CERTIFI_VERSION="2026.11.20"
CERTIFI_WHEEL="certifi-2026.11.20-py3-none-any.whl"
CERTIFI_SHA256="7422df25243767b9877031a2248cb14d09ddac9beee846f4cef3d5c9191d488f"

QUICKJS_VERSION="0.19.0"
QUICKJS_ARCHIVE="quickjs-amalgam-0.19.0.zip"
QUICKJS_URL="https://github.com/quickjs-ng/quickjs/releases/download/v0.19.0/quickjs-amalgam.zip"
QUICKJS_SHA256="755a7a2f1c432402e31d7b7e903be09ce30d73a3be6ed4c9f219e1c0621946c7"

FFMPEG_VERSION="9.0.3"
FFMPEG_ARCHIVE="ffmpeg-9.0.3.tar.xz"
FFMPEG_URL="https://www.ffmpeg.org/releases/ffmpeg-9.0.3.tar.xz"
FFMPEG_SHA256="ca9648b3add91f598ae8fecdddc18d8e58adc210efff22fd14a3ed39664aa7da"
FFMPEG_SIGNATURE_URL="https://www.ffmpeg.org/releases/ffmpeg-9.0.3.tar.xz.asc"
FFMPEG_KEY_URL="https://ffmpeg.org/ffmpeg-devel.asc"
FFMPEG_SIGNING_FINGERPRINT="FCF986EA15E6E293A5644F10B4322F04D67658D8"

LAME_VERSION="4.1"
LAME_ARCHIVE="lame-4.1.tar.gz"
LAME_URL="https://downloads.sourceforge.net/project/lame/lame/4.1/lame-4.1.tar.gz"
LAME_SHA256="9e429838b6f7d222c1c8b13aba22adf51a3dbb5e85ef835a1a9dc3d17967bb11"
