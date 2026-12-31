# achird notch

**English** · [한국어](README.ko.md)

A macOS notch app for people who work with AI coding agents. Approve requests, answer questions and check plan limits for Claude Code, Codex and Antigravity from the notch, and reopen your recent ChatGPT and Gemini chats. It also shows music, a file shelf, clipboard history, system status, battery and weather.

![An approval request, Claude Code sessions, ChatGPT chats, system and storage, battery and weather cards](.github/images/cards-en.webp)

## Install

1. Download **achird-notch-0.2.0.dmg** from the [latest release](https://github.com/steven0224-glitch/achird-notch/releases/latest) and open it.
2. Drag **achird notch** onto **Applications**, then open it from there. macOS blocks it the first time. Click **Done**.
3. In **System Settings > Privacy & Security**, scroll down to **Security** and click **Open Anyway** next to achird notch. Confirm with your Mac password.

The block appears because the app is free and not notarized by Apple, which needs a paid developer account. macOS asks once per version. If you would rather not trust a download, [build it yourself](#build-from-source).

You need a Mac with Apple silicon and macOS 15 or later. Glass backgrounds need macOS 26.

On first launch the notch opens by itself and walks you through five short steps. You can skip it, and run it again from the menu bar icon with **Take the Tour**.

It was built and tested on a MacBook with a notch, running macOS 27.3 with Xcode 27.3. Other combinations are untested.

### Update

Quit the app, download the new version and replace the old one in Applications. Settings and permissions stay.

## Connect your AI

Choose which agents to show in **Settings > Connections**. Session lists work right away. To approve from the notch, install the hooks from each agent's settings page. The app shows what it will write, makes a backup first and only touches its own entries.

| Agent | Reads | Approving from the notch |
| --- | --- | --- |
| Claude Code | Sessions, tasks, questions, last answers | Hooks in `~/.claude/settings.json` |
| Codex (ChatGPT app and terminal) | Sessions, model, context, plan limits | One hook in `~/.codex/hooks.json`, then allow it in Codex |
| Antigravity | Sessions, plan limits | Hooks in `~/.gemini/config/hooks.json`, for the tools you pick |

Claude plan limits, context and short replies also need the bundled `achird-bridge` mod. **Settings > Claude Code** shows the two commands that install it.

The ChatGPT and Gemini tabs on the Codex and Antigravity pages list your recent chats from those apps. Click one to open it in its app. If you prefer, **Settings > Connections** can show the ChatGPT, Claude or Gemini website inside the notch instead. You sign in there yourself, and Google may refuse the sign-in.

## What it does

- **Live activities** beside the closed notch: tasks finished, music, charging, headphones, timers, rain in the next hour.
- **Bubbles** next to the notch show each agent's state. Point at one for its sessions and limits, right-click to hide it.
- **Shelf**: drop files, photos or mail attachments on the notch and drag them out later. Convert images and merge PDFs from the right-click menu.
- **Clipboard history**, encrypted on disk, with search, pins and text recognition.
- **Music** from Apple Music, Spotify, YouTube Music (Pear), browsers and other players, with synced lyrics. Choose which apps appear in **Settings > Music**. There is also per-app volume, equalizer and spatial effects in **Settings > Audio** (off by default).
- **System and storage** card. Storage cleanup only moves things to the Trash.
- **Battery** with a 12-hour graph, power use and health, and **weather** with hourly and five-day forecasts.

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
| Accessibility ("System & App Protection Override" since macOS 27.3) | Pasting right after you pick a clipboard item, text snippets |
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
- **chatgpt.com, claude.ai or gemini.google.com** and the sites they load, only if you choose the web chat. The app does not read the page or its cookies.
- Your own Mac (`127.0.0.1`), for agent hooks and the Pear music player.

Gemini limits come from the Antigravity CLI, which contacts Google with its own login. The app never reads login files such as `~/.codex/auth.json`.

The ChatGPT and Gemini tabs read the chat lists those apps keep on this Mac (titles and times, never the messages). Gemini titles come from the visible sidebar of the Gemini app through Accessibility.

Data stays in `~/Library/Application Support/achird notch`, `~/Library/Logs/achird notch` and `~/Library/Caches/achird notch`. Clipboard history is encrypted with a key in your Keychain. The shelf list is plain JSON.

## Uninstall

1. Remove the hooks with **Remove…** in **Settings > Claude Code**, **Antigravity** and **Codex**.
2. Quit from the menu bar icon and move achird notch from your Applications folder to the Trash.
3. To remove its data too, move the three folders above to the Trash, then run:

```sh
defaults delete local.achird.notch
security delete-generic-password -s local.achird.notch -a clipboard-key
tccutil reset All local.achird.notch
```

## Build from source

You need Xcode 26 or later from the App Store. Open it once so it can finish installing. The Command Line Tools alone are not enough.

```sh
git clone https://github.com/steven0224-glitch/achird-notch.git
cd achird-notch
scripts/install.sh
```

The script builds the app, signs it on your Mac, puts it in `~/Applications/achird notch.app` and opens it. An app you build yourself is not blocked. To update, run `git pull` and then the script again. The previous version goes to the Trash.

macOS ties permissions to the app's signature. If Xcode has an Apple Development certificate, the script uses it and your permissions carry over. Without one, macOS may ask again after each build. To create a certificate, sign in with a free Apple ID in **Xcode > Settings > Accounts**, then add **Apple Development** under **Manage Certificates**. Moving between the download and your own build also changes the signature, so macOS asks again then too.

## Development

```sh
swift build
swift test
scripts/check-strings.sh       # finds text without an English translation
scripts/install.sh --stage-only  # builds the app bundle without installing it
```

`AchirdCore` holds the logic and has the tests, `AchirdNotch` holds the app. Korean source strings are the translation keys, and `Resources/Localizable.xcstrings` has the English.

## License

[GNU AGPL-3.0](LICENSE). The app contains code from boringNotch, Sapphire, Atoll, Glance, CodeIsland and NotchDrop, and interface details ported from uiarc. [THIRD_PARTY.md](THIRD_PARTY.md) lists what came from where and under which license.

achird notch is an independent project. It is not affiliated with or endorsed by Anthropic, OpenAI, Google or Apple. Claude, ChatGPT, Codex, Gemini and their marks belong to their owners and are used only to identify the services the app works with.
