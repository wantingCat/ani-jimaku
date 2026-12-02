# Kyomi (興味)

**Kyomi** is a dark-first anime immersion video player for **iPad and iPhone** built with Flutter and `libmpv` (`media_kit`). Watch `.mkv` anime with Crunchyroll/Netflix-scale Japanese subtitles, auto-retime out-of-sync subtitle files in one tap, and tap any word to pause and open a Yomitan dictionary popup.

## Core Features
- **Cinema-Grade Japanese Subtitles:** Large, high-contrast `Hiragino Sans` bold subtitles with rounded vector outlines, zero-box continuous kerning, automatic inline broadcast furigana (`魔法（まほう）`) ruby rendering, and optional `[効果音]` filtering.
- **Tap-to-Pause Yomitan Popup:** Character-level prefix scanning + Japanese rule-based deinflection (`食べさせられなかった` → `食べる`), `structured-content` definitions (Jitendex / JMdict), pitch accent contour graphs, frequency pills, clickable kanji breakdown (`KANJIDIC`), Japanese TTS, and local **Saved Words** bookmarking.
- **1-Tap Auto-Retime Subtitles:** Extracts embedded synced English subtitle tracks directly from `.mkv` containers and runs `alass`-style piecewise dynamic programming alignment to fix both constant shifts and mid-episode TV commercial breaks in `< 100 ms`.
- **Wi-Fi Drag & Drop Browser Server:** Start the built-in server (`http://<ipad-ip>:8080`) and batch-drop `.mkv` videos, `.srt`/`.ass` subtitles (auto-paired by episode number), and Yomitan `.zip` dictionaries straight from your PC browser.

## Building & Sideloading on iPad / iPhone via AltStore

### Option 1: Download Prebuilt `.ipa`
1. Go to the [**Actions**](https://github.com/wantingCat/ani-jimaku/actions) tab (or [**Releases**](https://github.com/wantingCat/ani-jimaku/releases)) and download **`Kyomi-AltStore-IPA`**.
2. Unzip it to get **`Kyomi.ipa`**, transfer it to your iPad/iPhone, and open it in **AltStore** or **SideStore** (`My Apps` → `+` → select `Kyomi.ipa`).

### Option 2: Fork / Push Your Own Build
1. Push to GitHub (`main` branch):
   ```bash
   git push -u origin main
   ```
2. GitHub Actions (`macos-latest`) automatically runs tests and builds `Kyomi.ipa` in ~8 minutes.

## License
MIT License — see [LICENSE](LICENSE).
