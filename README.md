# Kyomi (興味)

**Kyomi** is a dark-first anime immersion video player for **iPad and iPhone** built with Flutter and `libmpv` (`media_kit`). Watch `.mkv` anime with Crunchyroll/Netflix-scale Japanese subtitles, auto-retime out-of-sync subtitle files in one tap, and tap any word to pause and open a Yomitan dictionary popup.

## Core Features
- **Cinema-Grade Japanese Subtitles:** Large, high-contrast `Hiragino Sans` bold subtitles with rounded vector outlines, zero-box continuous kerning, automatic inline broadcast furigana (`魔法（まほう）`) ruby rendering, and optional `[効果音]` filtering.
- **Tap-to-Pause Yomitan Popup:** Character-level prefix scanning + Japanese rule-based deinflection (`食べさせられなかった` → `食べる`), `structured-content` definitions (Jitendex / JMdict), pitch accent contour graphs, frequency pills, clickable kanji breakdown (`KANJIDIC`), Japanese TTS, and local **Saved Words** bookmarking.
- **1-Tap Auto-Retime Subtitles:** Extracts embedded synced English subtitle tracks directly from `.mkv` containers and runs `alass`-style piecewise dynamic programming alignment to fix both constant shifts and mid-episode TV commercial breaks in `< 100 ms`.
- **Wi-Fi Drag & Drop Browser Server:** Start the built-in server (`http://<ipad-ip>:8080`) and batch-drop `.mkv` videos, `.srt`/`.ass` subtitles (auto-paired by episode number), and Yomitan `.zip` dictionaries straight from your PC browser.

## Installing on iPad / iPhone (AltStore & SideStore)

### Option 1: Add the Official AltStore / SideStore Repo (Recommended — Auto-Updates!)
Add this source URL in **AltStore** (`Sources` → `+`) or **SideStore** (`Sources` → `+`):

```text
https://raw.githubusercontent.com/wantingCat/ani-jimaku/altstore/source.json
```

Once added, install **Kyomi** directly from the Browse/Sources tab — future updates appear automatically inside AltStore!

### Option 2: Direct `.ipa` Download
1. Download **`Kyomi.ipa`** from the latest [**GitHub Release**](https://github.com/wantingCat/ani-jimaku/releases/latest) (or **`Kyomi-AltStore-IPA`** from [**Actions**](https://github.com/wantingCat/ani-jimaku/actions)).
2. Open `Kyomi.ipa` in **AltStore** or **SideStore** (`My Apps` → `+` → select `Kyomi.ipa`).

## License
MIT License — see [LICENSE](LICENSE).
