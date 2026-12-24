#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

fail() { echo "Quip: $*" >&2; exit 1; }
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || fail 'Run setup on an Apple silicon Mac in a native terminal, not Linux or Rosetta.'
os=$(sw_vers -productVersion)
[[ ${os%%.*} -ge 15 ]] || fail 'Quip requires macOS 15 or newer.'
xcode-select -p >/dev/null 2>&1 && xcrun --find clang >/dev/null 2>&1 && xcrun --sdk macosx --show-sdk-path >/dev/null 2>&1 ||
  fail 'Run xcode-select --install, finish the Apple installer, then rerun ./setup.sh.'

version=0.0.22
tools="$PWD/build/blood-$version"
if [[ -x "$tools/blood" || $(blood --version 2>/dev/null || true) != "blood $version "* ]]; then
  if [[ ! -x "$tools/blood" ]]; then
    mkdir -p build
    tmp=$(mktemp -d build/download.XXXXXX)
    trap 'rm -rf "$tmp"' EXIT
    echo "Downloading Blood $version into build/…"
    curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 \
      "https://github.com/anomalyco/blood/releases/download/v$version/blood-$version-macos-arm64.tar.gz" -o "$tmp/blood.tar.gz"
    echo "c25990eff1787df0a1be04a66173f5f46c32d0c9c90766ec3b28a70d6f17d5c4  $tmp/blood.tar.gz" | shasum -a 256 -c - || fail 'Blood checksum mismatch. Download discarded.'
    mkdir "$tmp/tools"
    # Blood scans this checkout recursively, including any bundled example programs.
    tar -xzf "$tmp/blood.tar.gz" -C "$tmp/tools" blood std-store LICENSE THIRD-PARTY-NOTICES.md
    mv "$tmp/tools" "$tools"
  fi
  export PATH="$tools:$PATH"
fi

blood test
blood check
blood lint
./build.sh
codesign --verify --strict build/Quip.app
app="$HOME/Applications/Quip.app"
if [[ -e "$app" || -L "$app" ]]; then
  diff -qr build/Quip.app "$app" >/dev/null || fail "A different app exists at $app. Move it aside before rerunning, or open build/Quip.app directly."
else
  mkdir -p "$HOME/Applications"
  ditto build/Quip.app "$app"
fi
codesign --verify --strict "$app"
open "$app"
sleep 1
ps -U "$(id -un)" -o comm= | grep -Fx "$app/Contents/MacOS/Quip" >/dev/null || fail "Couldn’t confirm launch. Open $app in Finder."
echo "Quip is running from $app. Press Control + Option + Space to open the picker."
