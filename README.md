# Quip

Search and copy still memes from the macOS menu bar. Press **Control + Option + Space** from any app, or click the smiling face. Pick a shortcut on first launch or change it later with **Command + comma**.

## Build on Apple silicon

Use macOS 15 or later, Xcode Command Line Tools and [Blood 0.0.22](https://github.com/anomalyco/blood/releases/tag/v0.0.22) on your PATH. Keep the compiler's `std-store` beside the executable.

```sh
blood test
blood check
blood lint
./build.sh
open build/Quip.app
```

The script builds a Blood static library and links it with the Objective-C AppKit host. It produces `build/Quip.app` and `build/Quip.zip`. Local builds are ad hoc signed, not notarized. Move the app to Applications before enabling launch at login.

## Use your own images

Drop images on the picker or press **Command + O**. Quip copies them into `~/Library/Application Support/Quip` and indexes text and labels with Apple Vision. Blood ranks exact matches, words and English sentence similarity using Apple Natural Language vectors. Results depend on the labels and captions. If the English model is unavailable, text search still works. Rename an image to describe the reaction when the caption alone doesn't convey it.

- Use the arrows to move, Return to copy a PNG, Escape to dismiss and Command + V to paste in the original app.
- Right-click to favourite, rename or remove a local copy. The library sorts by copy count, then newest first.
- Hide the Dock and menu bar icons independently. A working shortcut lets you hide both. Opening Quip again from Finder also brings it back.

## Optional online search

Get a [MemeStack API key](https://memestack.ai/developers/keys) and save it in Settings. Quip stores the key in macOS Keychain. Only the MemeStack tab sends searches to the service. Switching to that tab with text in the field also searches for that text. Queries run after a half-second pause and count against your account's quota.

Select an online result to copy it, or click its attribution to view the source. Quip doesn't add online results to the local index. No memes are bundled. See [MemeStack's terms and attribution requirements](https://memestack.ai/developers) before reusing an image.
