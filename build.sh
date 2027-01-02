#!/usr/bin/env bash
set -euo pipefail
set +x
root="$PWD"
: "${IPA_URL:?Add IPA_URL as a secret in the retrine group}"
case "$IPA_URL" in https://*) ;; *) echo "A private HTTPS download link is required"; exit 1;; esac
# Keep the link out of child process environments during checkout and compilation.
link="$IPA_URL"
unset IPA_URL PREBUILT GOROOT
# Builds on Retrine's newest beta. Music.patch was made for the beta named here; where a newer one has changed the same
# code, or does not compile with the patch, the build goes back to this one. RETRINE_TAG picks a beta by hand.
repo=https://github.com/oneulddu/Retrine.git
made_for=v1.0.5-beta.10
made_for_commit=2d70506077bec5b2360d8cdeea61d722cbd9f11e
newest_beta() {
  git ls-remote --tags --refs "$repo" 'v*-beta.*' | python3 -c '
import re, sys
found = []
for line in sys.stdin:
    match = re.search(r"refs/tags/(v(\d+)\.(\d+)\.(\d+)-beta\.(\d+))$", line.strip())
    if match:
        found.append((tuple(map(int, match.groups()[1:])), match.group(1)))
print(max(found)[1] if found else "")'
}
fetch_rev() {
  git init -q "$1"
  git -C "$1" fetch -q --depth 1 "$2" "$3"
  git -C "$1" checkout -q --detach FETCH_HEAD
  test "$(git -C "$1" rev-parse HEAD)" = "$3"
}
# Checks out a release with the patch on it, or says why not.
use_release() {
  local try
  for try in 1 2 3; do
    git fetch -q --depth 1 "$repo" "refs/tags/$1" && break
    [ "$try" = 3 ] && { echo "Cannot get Retrine $1 from GitHub."; return 1; }
    echo "Cannot reach GitHub (attempt $try of 3)"
    sleep $((try * 5))
  done
  git checkout -q --force --detach FETCH_HEAD || return 1
  git clean -qfd || return 1
  if [ "$1" = "$made_for" ] && [ "$(git rev-parse HEAD)" != "$made_for_commit" ]; then
    echo "Retrine $1 is not the version this patch was made for."; return 1
  fi
  if [ "$(tr -d '[:space:]' < version.txt)" != "${1#v}" ]; then
    echo "Release version disagrees with $1."; return 1
  fi
  git apply --check ../Music.patch 2>/dev/null || { echo "Music.patch does not fit Retrine $1."; return 1; }
  git apply ../Music.patch && git diff --check && git apply --reverse --check ../Music.patch || return 1
  grep -qs 'SGROwnSheetTakes' tweak/Sources/Redesigned/Own/OwnSheet.m && grep -qs 'SGRArriveContents' tweak/Sources/Redesigned/Kit/SGRArrive.x && grep -qs 'SGHoldStreamQuality' tweak/Sources/Shared/Lossless/LosslessQuality.x && grep -qs 'Search all settings' tweak/Sources/App/ModSettings.x || { echo "This Music.patch does not belong to this build.sh."; return 1; }
  bash scripts/check-layers.sh && python3 scripts/check-repo-rules.py || { echo "Retrine $1 with the patch fails its own checks."; return 1; }
  tag=$1
}
tag=
wanted="${RETRINE_TAG:-}"
[ -n "$wanted" ] || wanted=$(newest_beta) || wanted=
[ -n "$wanted" ] || { echo "Cannot read the list of betas, using $made_for"; wanted=$made_for; }
git init -q src
cd src
if ! use_release "$wanted"; then
  [ "$wanted" != "$made_for" ] || { echo "Run the build again later, or upload the Music.patch that belongs to this build.sh." >&2; exit 1; }
  echo "Going back to $made_for"
  use_release "$made_for" || { echo "Run the build again later, or upload the Music.patch that belongs to this build.sh." >&2; exit 1; }
fi
echo "Building on Retrine $tag"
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
git -C "$THEOS" submodule update --init --recursive
export HOMEBREW_NO_AUTO_UPDATE=1
command -v gmake >/dev/null || brew install make
bash scripts/install-ldid.sh "$root/bin"
python3 -m venv "$root/tools"
source "$root/tools/bin/activate"
python3 -m pip install pillow git+https://github.com/asdfzxcvbn/pyzule-rw.git@740d3716dcd98c20c000f12cdb88f1f0b2a533a4
export PATH="$root/bin:$HOME/.cargo/bin:$PATH"
if ! command -v rustup >/dev/null; then
  curl -fsSL --proto '=https' https://sh.rustup.rs -o "$root/rust-init.sh"
  sh "$root/rust-init.sh" -y --profile minimal --default-toolchain stable --no-modify-path
fi
rustup toolchain install stable --profile minimal
export RUSTUP_TOOLCHAIN=stable
rustup target add aarch64-apple-ios
rustc --version
cargo --version
install_go() {
  local gov file sha
  gov=$(awk '$1=="go"{print $2;exit}' WireGuard/go.mod)
  [[ "$gov" =~ ^[0-9]+[.][0-9]+[.][0-9]+$ ]] || { echo "Invalid Go version in WireGuard/go.mod" >&2; exit 1; }
  if ! command -v go >/dev/null || [ "$(go env GOVERSION)" != "go$gov" ]; then
    file="go$gov.darwin-arm64.tar.gz"
    curl -fsSL 'https://go.dev/dl/?mode=json&include=all' -o "$root/go.json"
    sha=$(python3 -c 'import json,sys; print(next(f["sha256"] for r in json.load(open(sys.argv[1])) for f in r["files"] if f["filename"]==sys.argv[2]))' "$root/go.json" "$file")
    rm -rf "$root/go"
    curl -fsSL "https://go.dev/dl/$file" -o "$root/$file"
    (cd "$root" && echo "$sha  $file" | shasum -a 256 -c - && tar -xzf "$file")
    export PATH="$root/go/bin:$PATH"
  fi
  test "$(go env GOVERSION)" = "go$gov"
  go version
}
export GOTOOLCHAIN=local
install_go
build() { make release IPA=ipa/spotify.ipa PIXIE=1 CLOVER=1 WIREGUARD=1 NO_PLUGINS=0 PREBUILT=; }
if ! build; then
  [ "$tag" != "$made_for" ] || { echo "Build failed" >&2; exit 1; }
  echo "Retrine $tag does not build with the patch. Building $made_for instead."
  git clean -qfdx -e '*.ipa'
  use_release "$made_for" || exit 1
  install_go
  build || { echo "Build failed" >&2; exit 1; }
fi
python3 - <<'PY'
from pathlib import Path
import zipfile, shutil
files=list(Path("out").glob("*.ipa"))
if len(files)!=1: raise SystemExit("Expected one release IPA")
with zipfile.ZipFile(files[0]) as z:
    names=z.namelist()
    libs=[n for n in names if n.endswith("/Frameworks/spotifyglass.dylib") and n.count("/")==3]
    if len(libs)!=1: raise SystemExit("Expected exactly one main uxvify library")
    binary=z.read(libs[0])
    for marker in ("SGAppleMusicLook","SGRSongWash","SGRArtistAboutSheet","SGAudioQualityChoice","SGRAccountBar","SGRLibraryCategoryRow","SGRMixHero","SGRExplorePage","SGRDiscoverCard","SGRDiscoverFeed","SGRDiscoverPlayer","SGRDiscoverLine","spotifyglass.redesign.pages.mix","SGRSoundPage","SGROwnPage","SGRBarFluidView","SGRLiveArtwork","SGROwnSongLine","SGROwnSearchPage","SGROwnMirrorPage","SGROwnRecentsPage","SGROwnUpdatesPage","SGROwnPlaylistsPage","SGROwnProfilePage","SGROwnAccountController","SGSpotifySettingsPage","SGROwnFrame","SGSpotifyEntry","spotifyglass.redesign.own","SGRSettingsField","SGRMixSearchField","spotifyglass.redesign.player.mix","Search all settings","≈160 kbps","≈320 kbps"):
        if not any(marker.encode(enc) in binary for enc in ("utf-8","utf-16le","utf-16be")):
            raise SystemExit("Missing compiled feature: "+marker+". Replace both Music.patch and build.sh.")
    print("Verified in the packaged app: Apple Music UI, song colours, account and artist sheets, Library page, quality picker and every uxvify setting")
    for part in ("/spotifyglass.dylib","/libsgwg.dylib","/Retrine.bundle/CloverShaders/","/SpotifyGlassLiveActivity.appex/","/OpenInRetrine.appex/","/OpenInRetrineSafari.appex/","Retrine_Crimson"):
        if not any(part in n for n in names): raise SystemExit("Missing release component: "+part)
    if z.testzip(): raise SystemExit("Output CRC failure")
dest=Path("../deliver")
dest.mkdir(exist_ok=True)
shutil.copyfile(files[0],dest/("AppleMusicUI-"+files[0].name))
PY
