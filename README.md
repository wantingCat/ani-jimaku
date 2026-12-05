# Kyomi Mobile (興味)

**Kyomi Mobile** is an open-source, dark-first Japanese anime immersion video player for **iPadOS, iOS, and Android** built with Flutter and `libmpv` (`media_kit`). Watch `.mkv` anime with Crunchyroll/Netflix-scale Japanese subtitles, auto-retime out-of-sync subtitle files in one tap, tap any word to pause and open an offline Yomitan dictionary popup, and sync two-way over Wi-Fi with **Kyomi Desktop**.

## Core Features
- **Cinema-Grade Japanese Subtitles:** Large, high-contrast bold subtitles with rounded vector outlines, inline broadcast furigana (`魔法（まほう）`) ruby rendering, optional `[効果音]` filtering, and automatic clearance above player controls.
- **Tap-to-Pause Yomitan Popup:** Character-level prefix scanning + Japanese rule-based deinflection (`食べさせられなかった` → `食べる`), `structured-content` definitions (Jitendex / JMdict), pitch accent contour graphs, frequency badges, clickable kanji breakdown (`KANJIDIC`), Japanese TTS, and **Saved Words** bookmarking.
- **1-Tap Auto-Retime Subtitles:** Extracts spoken dialogue tracks from `.mkv` containers (skipping forced `S&S` sign tracks) and runs confidence-gated piecewise alignment to fix constant shifts and mid-episode commercial breaks in `< 100 ms`.
- **Tokyo Night Poster Library:** Automatic AniList + `api.ani.zip` posters, hero banners, and bilingual episode titles stored inside `<SeriesFolder>/.kyomi_meta/` — deleting a show leaves zero leftover metadata or cached artwork on device.
- **Desktop ↔ Mobile Wi-Fi Sync & Browser Drop:** Instant UDP LAN discovery (`:48888`) for **Kyomi Desktop** two-way episode, subtitle, watch-progress, and saved-word sync — plus a browser drag-and-drop web UI (`http://<device-ip>:8080`).
- **Silent AniList Progress Sync:** Lightweight 88% completion scrobbling with an offline SQLite retry queue (for flights/trains) and strict non-regression protection.

---

## Installing on Android

Download **`Kyomi-arm64-v8a.apk`** (recommended slim 64-bit build for modern phones & tablets) or **`Kyomi-universal.apk`** from the latest [**GitHub Release**](https://github.com/wantingCat/kyomi-mobile/releases/latest).

- Releases are signed with a consistent key so future `.apk` updates install cleanly in-place (works out of the box with **Obtainium** pointed at `https://github.com/wantingCat/kyomi-mobile`).
- You can also copy anime folders directly over USB MTP into `Android/data/com.kyomi.kyomi/files/Media/`.

---

## Installing on iPad / iPhone (AltStore & SideStore)

### Option 1: Official AltStore / SideStore Repo (Recommended — Auto-Updates!)
Add this source URL in **AltStore** (`Sources` → `+`) or **SideStore** (`Sources` → `+`):

```text
https://raw.githubusercontent.com/wantingCat/kyomi-mobile/altstore/source.json
```

Once added, install **Kyomi** directly from the Browse/Sources tab — future updates appear automatically!

### Option 2: Direct `.ipa` Download
1. Download **`Kyomi.ipa`** from the latest [**GitHub Release**](https://github.com/wantingCat/kyomi-mobile/releases/latest).
2. Open `Kyomi.ipa` in **AltStore** or **SideStore** (`My Apps` → `+` → select `Kyomi.ipa`).

## License
MIT License — see [LICENSE](LICENSE).
