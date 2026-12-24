#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
cache=build/tinyclip
resources=build/Quip.app/Contents/Resources
model=https://huggingface.co/abhinavmathur/keeplo-tinyclip-coreml/resolve/6ee64a31ccf4d59dc2441670f0b9a57f3a0b7425/compact
tokenizer=https://huggingface.co/openai/clip-vit-base-patch32/resolve/3d74acf9a28c67741b2f4f2ea7635f0aaf6f0268

fetch() {
  local path="$cache/$2" sha="$3"
  if [[ -f "$path" ]] && echo "$sha  $path" | shasum -a 256 -c - >/dev/null 2>&1; then
    return
  fi
  echo "Downloading $2…"
  mkdir -p "$(dirname "$path")"
  curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 "$1/$2" -o "$path.part"
  echo "$sha  $path.part" | shasum -a 256 -c - >/dev/null
  mv "$path.part" "$path"
}

image=tinyclip_compact_image.mlpackage
text=tinyclip_compact_text.mlpackage
fetch "$model" "$image/Manifest.json" 51acb89f10ee2b6fa860ddb78a43d30130b970b37d6963c2b8c09939b1e1a7f5
fetch "$model" "$image/Data/com.apple.CoreML/model.mlmodel" 47bdfe24a19edadc38ed06917b0d5b4f07eb3fd61e71d3d7453df3c200e6b86a
fetch "$model" "$image/Data/com.apple.CoreML/weights/weight.bin" ad19f61f35a35150047ed3c6197a20f064d582f9e27dfd400983c70aa18d5e84
fetch "$model" "$text/Manifest.json" f035506570ab696ac648c25b13ae4255574ab83779c1b4a8f87c579a19b4de13
fetch "$model" "$text/Data/com.apple.CoreML/model.mlmodel" bf876dfc5d3f5417271528513fee80d41bbedf6e3e67aad13e1e90fa7058c38c
fetch "$model" "$text/Data/com.apple.CoreML/weights/weight.bin" 1f78faec5a253187be371286bc600f26fe6354cd2c6122d8621189f778ca7b78
fetch "$tokenizer" merges.txt f526393189112391ce6f9795d4695f704121ce452c3aad1f5335cc41337eba85
fetch "$tokenizer" vocab.json 5047b556ce86ccaf6aa22b3ffccfc52d391ea4accdab9c2f2407da5b742d4363

# Core ML generates different binary metadata on each compile. Reuse verified
# outputs so setup can recognize an unchanged installation on the next run.
manifest="$cache/compiled.sha256"
if ! shasum -a 256 -c "$manifest" >/dev/null 2>&1; then
  xcrun swift models/compile.swift "$resources" "$cache/$image" "$cache/$text"
  find "$resources"/tinyclip_*.mlmodelc -type f -print0 | xargs -0 shasum -a 256 > "$manifest"
  shasum -a 256 models/prepare.sh models/compile.swift >> "$manifest"
fi
cp "$cache/merges.txt" "$cache/vocab.json" models/NOTICE.txt "$resources/"
