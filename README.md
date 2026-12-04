# Instran

[日本語](README.ja.md)

A macOS menu bar app that translates in place, in any app.

![Instran in Slack, Notes, TextEdit and Figma](docs/media/demo.gif)

Free and open source. Translation runs on the Mac by default (Apple's built-in Translation), so no API key or account is needed. DeepL, Claude and OpenAI can be chosen instead.

- **Write**: type in your language, press the translate key, and the text in the field is replaced with the translation in the other person's language.
- **Select**: select any sentence and press the translate key. In a text field the selection is replaced; elsewhere the translation appears as a subtitle.
- **Read**: rest the mouse pointer on text in another language and a subtitle with the translation appears next to the pointer. The part that was translated is outlined, so you can see where it starts and ends.

Your language and the other person's language are set in Settings (default: your system language and English).

## Requirements

- macOS 26 or later (the on-device translation API used without UI requires it)
- Xcode with Swift 6 to build from source

## Install

**Option A: download** (no Xcode needed)

1. Download `Instran.zip` from [Releases](../../releases), unzip it, and move `Instran.app` to `/Applications`.
2. Open it. The app is not notarized by Apple, so macOS will say it cannot verify the developer. Click **Done**.
3. Open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway** next to Instran. Confirm once more.

You only need to do this the first time.

**Option B: build from source** (needs Xcode)

```bash
git clone https://github.com/ueki-shun/instran.git
cd instran
scripts/build.sh
```

This builds the app and copies it to `~/Applications/Instran.app`.

Builds from `scripts/build.sh` are ad-hoc signed by default. macOS may ask you to re-grant the permissions below after each rebuild. Set `INSTRAN_SIGN_IDENTITY` to a code-signing certificate name to avoid that.

## Permissions

The first-run window ("Instran setup") walks through these. You can reopen it from Settings.

| Permission | Why |
|---|---|
| Accessibility | Read the focused text field and the text under the pointer, and write the translation back |
| Input Monitoring | Detect the translate key and the shortcuts below. Key presses are used on the device only to decide what to do |
| Screen Recording | Only for the optional on-screen text recognition: when no text can be read from the app under the pointer, a small area around the pointer is captured and recognized (OCR) on the device |

## Engines

Choose the engine in Settings. A fallback engine can be set for when the main one fails.

| Engine | Notes |
|---|---|
| Apple (default) | The Mac's built-in translation. Runs on the device. Language data may need to be installed (Settings shows a button to open System Settings) |
| DeepL | Needs your API key (Free or Pro). Formality can be adjusted |
| Claude | Needs your Anthropic API key. Style instructions and model can be set |
| OpenAI | Needs your API key. Style instructions and model can be set |
| Chrome | Uses Chrome's built-in Translator API through a small local page (`127.0.0.1:47812`). Keep the "Instran bridge" tab open in Chrome |

With DeepL, Claude and OpenAI, only the text being translated is sent to that company's API. With Apple and Chrome, text stays on your Mac.

## Shortcuts

| Shortcut | Action |
|---|---|
| Cmd+Return (default) | Translate. Changeable in Settings to Opt+Return, Ctrl+Return, Ctrl+Opt+Return or Opt+Cmd+T |
| Opt+Cmd+J | Cycle the write mode: translate / translate + original / off |
| Opt+Cmd+K | Turn hover subtitles on or off |
| Cmd+, | Open Settings |

If there is nothing to translate, the translate key is passed through to the app unchanged. "Translate + original" appends the original text after a blank line.

## Known limitations

- When there is nothing to translate, the translate key is not passed on to the app, so a message is not sent by mistake. A short notice appears instead. The key is passed on only when the text is already in the other person's language (press again to send) or in a password field.
- Figma (the desktop app, or figma.com in a browser): while you are editing a text layer or a comment, the selection (or the whole layer) is replaced. On the canvas itself (a selected layer, not in text editing) the selection is only shown as a subtitle. Other non-text-field surfaces behave the same way.
- Apps whose text fields are not visible to the Accessibility API (web pages in Chrome and other browsers, for example) are handled through the clipboard: Instran copies the field, replaces it only if what was copied is plain text, and does nothing for files, images, design layers or a range of spreadsheet cells.
- Some kinds of app are handled more carefully. Terminals: selected text is shown as a subtitle and nothing is written. Code editors (Xcode, VS Code and others): only the selection is replaced, never the whole file. Canvas apps (Photoshop, InDesign, Keynote and others): Select All is never sent. Whole-field replacement stops at 4,000 characters; select the part to replace instead.
- Electron apps and others that do not accept writes through the Accessibility API are handled by paste through the clipboard (the clipboard is restored afterwards).
- Language detection can be wrong for very short text.
- Apple engine: on-device translation takes about 0.5 seconds per sentence, and about 1.5 seconds the first time.

## Privacy

- Key presses are used on the device only to decide whether to translate. They are not stored or sent anywhere.
- The log (`~/Library/Logs/Instran.log`) records direction, character count, duration and path only. Text is never written to it.
- API keys are stored in the macOS Keychain, not in the config file.
- Settings are in `~/Library/Application Support/Instran/config.json`.

## Build

```
swift build        # debug build
swift test         # tests for the pure logic (InstranCore)
scripts/build.sh   # release build, assemble Instran.app, sign, copy to ~/Applications
```

`scripts/build.sh` passes the real SDK version to the linker. Without it, SwiftPM records the deployment target as the SDK version and Translation.framework treats the app as old, reporting the on-device engine as not installed. See [docs/DESIGN.md](docs/DESIGN.md) for this and other design decisions.

To sign with a Developer ID, notarize, and produce a distributable zip in `dist/`, see `scripts/notarize.sh` (store credentials once with `xcrun notarytool store-credentials`; the script takes the identity and profile name from arguments or environment variables).

## License

MIT. See [LICENSE](LICENSE).
