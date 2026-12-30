# Licenses and notices

Illucet's original code is licensed under [GPL-3.0](../LICENSE), copyright 2026 Illucet contributors. Third-party components retain their own notices and licenses. The release includes complete notices and exact native-source inputs for rebuilding the linked libraries.

| Component | Pinned version | License in pinned artifact | Notes |
| --- | --- | --- | --- |
| [YouTubeKit](https://github.com/b5i/YouTubeKit/tree/6532af39da4c1612b0a1af603792419d8fb0e67f) | `6532af39da4c` | MIT | Includes SwiftyJSON (MIT). Both notices are in `ThirdPartyNotices.txt`. The JavaScript resource retains its upstream notices. |
| CPython | 3.15.3 | Python Software Foundation License and historical notices | Full text is bundled at `python/lib/python3.15/LICENSE.txt`. |
| yt-dlp | 2026.12.22.232701 | Unlicense | Pure Python; pinned wheel license is under its `.dist-info/licenses` directory. |
| yt-dlp EJS | 0.9.0 | Unlicense AND MIT AND ISC | Metadata covers EJS plus its bundled JavaScript dependencies. |
| QuickJS-ng | 0.19.0 | MIT | Copyright/permission notice is present in the pinned amalgamation header. |
| FFmpeg | 9.0.3 | LGPL 2.1-or-later for this configuration | `--enable-gpl`, `--enable-nonfree`, and GPL external codecs are not enabled. |
| LAME | 4.1 | LGPL-2.0-or-later | Linked statically for MP3 encoding. Keep acknowledgment and relinking materials. |
| certifi CA bundle | 2026.11.20 | Mozilla Public License 2.0 | The bundled certificate data carries the pinned wheel notice. |
| aria2 | 1.37.0 | GPL-2.0-or-later, used under GPL-3.0 in this combination | HTTP/HTTPS-only static library; pinned source and build scripts included. |
| Instaloader | 4.16.1 | MIT | Instagram post extraction. The separately bundled packages retain the wheel hash and notices. |
| BgUtils | 4.0.3 | MIT | Local YouTube proof tokens. Exact source, package and bundle pins are in `Config/TokenProvider.json`. |
| Requests | 2.34.2 | Apache-2.0 | Pure-Python image extraction networking. |
| urllib3 / idna / charset-normalizer | 2.8.1 / 3.22 / 3.5.3 | MIT / BSD-3-Clause / MIT | Exact universal-wheel pins are in `Config/ImageDependencies.json`; license texts accompany the wheels. |

Site glyphs are from [Simple Icons](https://github.com/simple-icons/simple-icons),
distributed under [CC0](https://github.com/simple-icons/simple-icons/blob/develop/LICENSE.md).
They identify the source website; no endorsement is implied.

CPython's iOS support build also contains the following libraries. Build tools and
unused GPL command-line programs in source archives are not bundled app libraries.

| Library | Version | Applicable library license |
| --- | --- | --- |
| OpenSSL | 3.5.10 | Apache-2.0 |
| bzip2 | 1.0.8 | bzip2 license (BSD-style) |
| libffi | 3.4.7 | MIT |
| mpdecimal | 4.0.0 | BSD-2-Clause |
| liblzma (XZ) | 5.6.4 | 0BSD |
| zstd | 1.6.0 | BSD-3-Clause option of BSD/GPL dual license |
| Expat in CPython | 2.11.0 | MIT |
| HACL* in CPython | `8ba599b2f6c9701b3dc961db895b0856a2210f76` | MIT |
| CPython Apple source-dependency recipes | Pinned commits | MIT with build-source notices retained |

Their exact upstream
archives and hashes are recorded in `Vendor/PythonSourceDeps.sha256`.
The release notices include the complete texts from those verified build inputs.

## FFmpeg/LAME configuration boundary

The tracked FFmpeg build must remain LGPL:

- no `--enable-gpl`;
- no `--enable-nonfree`;
- no libx264, libx265, or other GPL/nonfree codec dependency;
- libmp3lame is the only enabled external codec library;
- FFmpeg and LAME source versions, build flags, modifications, and relink
  materials must remain available as required by their licenses.

Illucet currently uses unmodified upstream FFmpeg and LAME sources. The narrow
Illucet C bridge is application code and is built separately from the upstream
source tree.

## SponsorBlock icon

The Settings row uses the unmodified plain shield/play icon by munadikieh from
[SponsorBlock's upstream assets](https://github.com/ajayyy/SponsorBlock/blob/master/public/icons/IconSponsorBlocker256px.png),
without the dollar badge. Its SHA-256 is
`a3cf4236f66f33b7135fc33d6028072c0d2d26d231e1780152168bc97f4effc3`.
The [Commons logo record](https://commons.wikimedia.org/wiki/File:SponsorBlockLogo.png)
classifies the geometric logo as public domain and also carries an LGPL-3.0-or-later
notice. This is an attribution/provenance record, not a grant of trademark rights.
The app identifies the SponsorBlock integration and credits its logo author in
About & licenses.

## Source locations

SponsorBlock category descriptions are copied from the official English
[ExtensionTranslations revision 166548e9](https://github.com/ajayyy/ExtensionTranslations/blob/166548e90223a11c57713439080c1903b8853bd6/en/messages.json),
used by [SponsorBlock](https://github.com/ajayyy/SponsorBlock). Copyright the
SponsorBlock contributors; upstream SponsorBlock is GPL-3.0. Full
category names and descriptions are available in the app's category popovers.

Pinned source/download hashes and URLs live in `Config/Dependencies.sh`.
`Scripts/fetch-stage0-dependencies.sh` verifies them. Generated frameworks are
intentionally ignored; a clean build must recreate them from those sources and
the tracked scripts.

## License boundaries

The application uses GPL-3.0. aria2 permits version 2 or later, so the combined application uses version 3; it does not have the GPL-2.0-only gallery-dl restriction. Third-party code, notices, artwork and library
sources retain their own licenses.
The former in-process GPL-2.0-only gallery-dl package is excluded from the runtime
because its license is incompatible with this GPL-3.0 combination. Image adapters
are application code or use the MIT-licensed Instaloader package.

An MIT release of original application files would require verified ownership or
permission from their copyright holders. The initial Git snapshot and author count
alone do not establish that permission. SponsorBlock descriptions and other copied
third-party material retain their existing terms. Previously distributed GPL copies
keep their existing permissions.

Release checks cover the actual nested runtime distribution metadata as well as
privacy. They are technical checks, not a determination of legal clearance.

Complete distribution notices are in [ThirdPartyNotices.txt](ThirdPartyNotices.txt), also included in the app and release. Native source archives and the source tag accompany each public app release.

`Scripts/package-native-sources.py` packages the exact upstream archives, support-library recipes, patches and build scripts with neutral archive metadata. Additional source digests are pinned in `Config/NativeSupportSources.json`.
