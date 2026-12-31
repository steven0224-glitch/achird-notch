# achird notch

**English** · [한국어](README.ko.md)

A macOS notch app for people who work with AI coding agents. Approve requests, answer questions and check plan limits for Claude Code, Codex and Gemini (Antigravity) from the notch, next to music, a file shelf, clipboard history, system status, battery and weather.

![An approval request, the Claude session list, system and storage, and battery and weather cards](.github/images/cards-en.webp)

## Install

There is no prebuilt download. You build the app from source on your own Mac, which takes one command and a few minutes.

You need:

- macOS 15 or later. Glass backgrounds need macOS 26.
- Xcode 26 or later, from the App Store. Open it once so it can finish installing. The Command Line Tools alone are not enough.

```sh
git clone https://github.com/steven0224-glitch/achird-notch.git
cd achird-notch
scripts/install.sh
```

The script builds the app, signs it on your Mac, puts it in `~/Applications/achird notch.app` and opens it. It never asks for your password. On first launch the notch opens by itself and walks you through five short steps. You can skip it, and run it again from the menu bar icon with **Take the Tour**.

It was built and tested on an Apple silicon MacBook with a notch, running macOS 27.3 with Xcode 27.3. Other combinations are untested.

### Keep permissions across updates

macOS ties permissions to the app's signature. If Xcode has an Apple Development certificate, the script uses it and your permissions carry over. Without one it signs locally, and macOS may ask again after each update. To create a certificate, sign in with a free Apple ID in **Xcode > Settings > Accounts**, then add **Apple Development** under **Manage Certificates**.

### Update

```sh
git pull
scripts/install.sh
```

The previous version goes to the Trash.

## Connect your AI

Choose which agents to show in **Settings > Connections**. Session lists work right away. To approve from the notch, install the hooks from each agent's settings page. The app shows what it will write, makes a backup first and only touches its own entries.

| Agent | Reads | Approving from the notch |
| --- | --- | --- |
| Claude Code | Sessions, tasks, questions, last answers | Hooks in `~/.claude/settings.json` |
| Codex (ChatGPT app and terminal) | Sessions, model, context, plan limits | One hook in `~/.codex/hooks.json`, then allow it in Codex |
| Gemini (Antigravity) | Sessions, plan limits | Hooks in `~/.gemini/config/hooks.json`, for the tools you pick |

Claude plan limits, context and short replies also need the bundled `achird-bridge` mod. **Settings > Claude** shows the two commands that install it.

## What it does

- **Live activities** beside the closed notch: tasks finished, music, charging, headphones, timers, rain in the next hour.
- **Bubbles** next to the notch show each agent's state. Point at one for its sessions and limits, right-click to hide it.
- **Shelf**: drop files, photos or mail attachments on the notch and drag them out later. Convert images and merge PDFs from the right-click menu.
- **Clipboard history**, encrypted on disk, with search, pins and text recognition.
- **Music** with synced lyrics, plus per-app volume, equalizer and spatial effects in **Settings > Audio** (off by default).
- **System, storage, battery and weather** cards. Storage cleanup only moves things to the Trash.

| Shortcut | Action |
| --- | --- |
| ⌃⌥N | Open or close the notch. ← → change page, Esc closes |
| ⌃⌥V | Clipboard picker |
| ⌃⌥O | Copy text from an area of the screen |

The app follows your Mac's language: Korean, or English for everything else. To choose one, use **System Settings > General > Language & Region > Applications**.

There is also a **face test** window. It is an experiment that compares your face on this Mac and forgets it when the window closes. It does not unlock your Mac, and a photo can fool it.

## Permissions

Nothing is required. A feature asks when you first use it, and only that feature stops if you say no.

| Permission | Used for |
| --- | --- |
| Location | Weather for where you are. You can choose a city instead |
| Accessibility | Pasting right after you pick a clipboard item, text snippets |
| Input Monitoring | Text snippets |
| Screen & System Audio Recording | ⌃⌥O text recognition, per-app volume and equalizer |
| Full Disk Access (optional) | A complete breakdown on the storage card |
| Camera | The face test |
| Desktop and Downloads folders | Adding new screenshots to the shelf, download alerts (off by default) |

## Privacy

No analytics, no crash reports, no account. The app sends requests only to:

- **Open-Meteo**, for weather: coordinates rounded to two decimals, or a city name.
- **LRCLIB**, and for some songs **NetEase Cloud Music** and **YouTube**, for lyrics: title, artist, album and length of the song you are playing. Turn it off in **Settings > Music**.
- **YouTube and Google image servers**, for album art.
- Your own Mac (`127.0.0.1`), for agent hooks and the Pear music player.

Gemini limits come from the Antigravity CLI, which contacts Google with its own login. The app never reads login files such as `~/.codex/auth.json`.

Data stays in `~/Library/Application Support/achird notch`, `~/Library/Logs/achird notch` and `~/Library/Caches/achird notch`. Clipboard history is encrypted with a key in your Keychain. The shelf list is plain JSON.

## Uninstall

1. Remove the hooks with **Remove…** in **Settings > Claude**, **Gemini** and **GPT**.
2. Quit from the menu bar icon and move `~/Applications/achird notch.app` to the Trash.
3. To remove its data too, move the three folders above to the Trash, then run:

```sh
defaults delete local.achird.notch
security delete-generic-password -s local.achird.notch -a clipboard-key
tccutil reset All local.achird.notch
```

## Development

```sh
swift build
swift test
scripts/check-strings.sh       # finds text without an English translation
scripts/install.sh --stage-only  # builds the app bundle without installing it
```

`AchirdCore` holds the logic and has the tests, `AchirdNotch` holds the app. Korean source strings are the translation keys, and `Resources/Localizable.xcstrings` has the English.

## License

[GNU AGPL-3.0](LICENSE). The app contains code from boringNotch, Sapphire, Atoll, Glance, CodeIsland and NotchDrop. [THIRD_PARTY.md](THIRD_PARTY.md) lists what came from where and under which license.

achird notch is an independent project. It is not affiliated with or endorsed by Anthropic, OpenAI, Google or Apple. Claude, ChatGPT, Codex, Gemini and their marks belong to their owners and are used only to identify the services the app works with.
