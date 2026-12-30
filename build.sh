#!/usr/bin/env bash
set -euo pipefail
set +x
root="$PWD"
: "${IPA_URL:?Add IPA_URL as a secret in the retrine group}"
case "$IPA_URL" in https://*) ;; *) echo "A private HTTPS download link is required"; exit 1;; esac
# Keep the link out of child process environments during checkout and compilation.
link="$IPA_URL"
unset IPA_URL PREBUILT GOROOT
rev=50210a05dd53a249921a455e8578fc00f7e35032
fetch_rev() {
  git init -q "$1"
  git -C "$1" fetch -q --depth 1 "$2" "$3"
  git -C "$1" checkout -q --detach FETCH_HEAD
  test "$(git -C "$1" rev-parse HEAD)" = "$3"
}
fetch_rev src https://github.com/oneulddu/Retrine.git "$rev"
cd src
git apply --check ../Music.patch
git apply ../Music.patch
git diff --check
git apply --reverse --check ../Music.patch
bash scripts/check-layers.sh
python3 scripts/check-repo-rules.py
xcodebuild -version
sdk=$(xcrun --sdk iphoneos --show-sdk-version)
python3 -c 'import sys; sys.exit(0 if tuple(map(int,sys.argv[1].split(".")[:2])) >= (26,5) else "Select Xcode with iOS SDK 26.5 or later")' "$sdk"
test "$(uname -m)" = arm64
mkdir -p ipa
trap 'rm -f "$root/src/ipa/spotify.ipa"' EXIT
IPA_URL="$link" python3 -B scripts/download-ipa.py
unset link
python3 -B scripts/validate-ipa.py ipa/spotify.ipa
python3 - <<'PY'
import zipfile
with zipfile.ZipFile("ipa/spotify.ipa") as z:
    if any(n.endswith("/spotifyglass.dylib") or "/Retrine.bundle/" in n for n in z.namelist()):
        raise SystemExit("This is already a Retrine package. Supply a clean Spotify base.")
PY
export THEOS="$root/theos"
fetch_rev "$THEOS" https://github.com/theos/theos.git 8167f59de02fd32cf45b16bfcb1330dfa5c9974c
