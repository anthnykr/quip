# Quip

Find a meme by describing it, press Return to copy it, then paste it into your chat. Quip runs on Apple silicon Macs with macOS 15 or newer. Your local library works without an account or API key.

<img src="docs/quip.png" width="554" alt="Quip showing MemeStack results for “hand on shoulder” with the first meme selected">

## Set up Quip

**Using an AI agent?** Send this to an agent that can run commands on your Mac:

> Set this up on my Mac: https://github.com/anthnykr/quip

**Using Terminal?** Run these commands on your Mac. If you already have the source, run just `./setup.sh` from the folder containing this README.

```sh
git clone https://github.com/anthnykr/quip.git
cd quip
./setup.sh
```

Setup checks the Mac and developer tools, downloads and verifies [Blood 0.0.22](https://github.com/anomalyco/blood/releases/tag/v0.0.22) in `build/` if needed, runs the tests and builds the app. It installs Quip in `~/Applications` and opens it. No Homebrew, sudo or shell profile changes are needed.

- If the developer tools are missing, run `xcode-select --install`. The Mac user must finish Apple’s installer. Then rerun `./setup.sh`.
- If a different `~/Applications/Quip.app` exists, setup leaves it alone. Ask before replacing it. Quit any running copy before switching versions.
- If setup succeeds, look for **Welcome to Quip** or the picker. Choose **Get started** on first launch. Press **Control + Option + Space** to hide and reopen the picker, or click the smiling face in the menu bar. Change the shortcut in Settings with **Command + comma**.

Agents: report the installed path and what you verified. Leave image imports, launch at login and the optional API key to the user. Never ask for a key in chat.

## Use your own images

Click **+** or press **Command + O** to import still images. To drag from Finder, start dragging, press **Control + Option + Space** while holding the files, then drop them on the picker.

Quip copies images into its sandbox and shows the newest imports first in **My Library**. You can copy them while indexing runs. Apple Vision reads captions and labels objects. TinyCLIP 40M turns each image into a 2 KB visual embedding on your Mac, including earlier imports on first launch. Search for an English description like “annoyed cat” even if the file is named `IMG_1234.png`. Names, captions and labels rank ahead of visual matches. Short or highly fragmented queries use text matching alone. Bookmarks match their names and tags only.

The first build downloads about 90 MB of [TinyCLIP Core ML models](https://huggingface.co/abhinavmathur/keeplo-tinyclip-coreml) and tokenizer files. Quip verifies pinned SHA-256 checksums, compiles the models locally and bundles them with the app. Visual search works offline. See [model credits and licenses](models/NOTICE.txt).

Quip uses macOS App Sandbox with read-only access to files you choose and outgoing network access for MemeStack. It stores the library in `~/Library/Containers/app.quip.memes/Data/Library/Application Support/Quip`. Earlier builds used `~/Library/Application Support/Quip`. Quip leaves that folder untouched. To bring old images into the new library, select them with **+**. Bookmarks, favorites and usage counts don’t transfer.

- Use the arrows to move, Return to copy a PNG, Escape to dismiss and Command + V to paste in the original app.
- Right-click or Control-click the menu bar icon to open **Settings…** or **Quit Quip**.
- Right-click a meme to add it to **Favorites**, rename it or remove it. Removing a meme deletes only Quip’s copy. The library sorts by copy count, then newest first.
- Hide the Dock and menu bar icons independently. A working shortcut lets you hide both. Opening Quip again from Finder also brings it back.

## Optional online search

Get a [MemeStack API key](https://memestack.ai/developers/keys) and save it in Settings. Quip stores the key in macOS Keychain. **All** opens with your most-used memes followed by trending memes from MemeStack. If your library is empty, you’ll see trending memes first.

In **All**, local matches appear immediately. After you stop typing for 300 ms, Quip sends your query to MemeStack and adds online matches below yours. **My Library** and **Favorites** search locally. Switching back to **All** clears your private search.

Click the bookmark on a result or right-click and choose **Save to My Library**. Quip saves the link immediately, using your search as its name or assigning a number for trending memes. Right-click it in **My Library** to rename it, add searchable tags or remove it. Quip keeps the post ID, your labels, favorites and usage counts on this Mac. Removing the key keeps your bookmarks.

Pause on a highlighted MemeStack result for a quarter second and Quip starts loading the full image in memory. Press Return to copy it, even while it’s loading. Quip doesn’t save the image to disk.

Quip accepts only still PNG, JPEG and WebP images from MemeStack. It checks the image contents and rejects images over 8,192 pixels on either side or 16 megapixels in total. It stops downloads over 4 MB for previews and API responses or 25 MB for full images. Previews fit within 320 × 320 pixels. These limits don’t change local imports.

Globe badges mark bookmarks. Loading them needs an internet connection and a key. Quip sends visible bookmark IDs in batches, even in My Library and Favorites, but never sends those tabs’ search text or your files. Searches, trending and bookmark lookups count against your quota. Quip clears cached results and previews after at most 24 hours, on key changes or when you quit. Verified Creator works, results with required credits and results without rights information open as links instead of downloading. See [MemeStack’s API terms](https://memestack.ai/terms).

## Build without installing

With Blood 0.0.22 on your PATH, run `./build.sh` to link the Blood search library with the native AppKit host. If setup downloaded Blood, run `export PATH="$PWD/build/blood-0.0.22:$PATH"` first. Run `blood test`, `blood check` and `blood lint` to check changes. Run `open build/Quip.app` to try the local build without installing it.

After building, run the native image checks on macOS without a MemeStack key:

```sh
clang -fobjc-arc -Ibuild -Inative tests/images.m native/Library.m native/TinyCLIP.m build/quip.a \
  -framework AppKit -framework Vision -framework CoreML -framework ImageIO \
  -framework CoreGraphics -framework UniformTypeIdentifiers -framework Foundation \
  -o build/test-images && build/test-images
```
