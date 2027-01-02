#!/usr/bin/env bash
set -euo pipefail
set +x

# --- App file name, name on the Home Screen, app ID ---
export APP_NAME="uxvify-v0.2127-beta.2"
export DISPLAY_NAME="uxvify"
export BUNDLE_ID="com.uxvify.client"

# --- Setup ---
root="$PWD"
: "${IPA_URL:?Add IPA_URL as a secret in the retrine group}"
case "$IPA_URL" in https://*) ;; *) echo "A private HTTPS download link is required"; exit 1;; esac
link="$IPA_URL"
unset IPA_URL PREBUILT GOROOT

# --- Music.patch ---
patch_size=3140200
patch_sum=be082e615f881a30ca0c300f4c27454de7d3596554ffe1c6a407bc53b1ef943c
patch_is_right() { [ "$( (shasum -a 256 Music.patch 2>/dev/null || sha256sum Music.patch) | cut -d' ' -f1)" = "$patch_sum" ]; }
check_patch() {
  [ -f Music.patch ] || { echo "Music.patch is missing. Put it next to build.sh."; return 1; }
  patch_is_right && { echo "Music.patch is complete"; return 0; }
  local size; size=$(wc -c < Music.patch | tr -d ' ')
  LC_ALL=C tr -d '\r' < Music.patch > Music.clean && mv Music.clean Music.patch
  patch_is_right && { echo "Music.patch is complete (line endings repaired)"; return 0; }
  echo "Music.patch is not the one that belongs to this build.sh."
  echo "It has $size bytes and should have $patch_size."
  if [ "$size" -eq 0 ]; then echo "The uploaded file is empty. Upload it again."
  elif [ "$(head -c 20 Music.patch)" != "====================" ]; then echo "The uploaded file is not a Music.patch. Upload the right file."
  elif ! LC_ALL=C grep -aq '^BUILD AND CHECKS' Music.patch; then echo "The upload was cut off. Upload the file itself, do not paste its text."
  else echo "It is from another version, was cut off, or was changed by the upload. Upload Music.patch and build.sh from the same message."; fi
  return 1
}
check_patch >&2 || exit 1
: "${UNRELEASED_API_URL:?Set UNRELEASED_API_URL to the HTTPS origin of your hosted api/app.py}"
export UNRELEASED_API_URL

# --- Retrine version ---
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
  git apply --check ../Music.patch 2>../patch.log || { echo "Music.patch does not fit Retrine $1."; grep '^error' ../patch.log | head -5; return 1; }
  git apply ../Music.patch && git diff --check && git apply --reverse --check ../Music.patch || return 1
  grep -qs 'SGROwnSheetTakes' tweak/Sources/Redesigned/Own/OwnSheet.m && grep -qs 'SGRArriveContents' tweak/Sources/Redesigned/Kit/SGRArrive.x && grep -qs 'SGHoldStreamQuality' tweak/Sources/Shared/Lossless/LosslessQuality.x && grep -qs 'Search all settings' tweak/Sources/App/ModSettings.x || { echo "This Music.patch does not belong to this build.sh."; return 1; }
  bash scripts/check-layers.sh && python3 scripts/check-repo-rules.py || { echo "Retrine $1 with the patch fails its own checks."; return 1; }
  python3 - <<'PYAPI' || return 1
import os, re
from pathlib import Path
origin = os.environ["UNRELEASED_API_URL"].rstrip("/")
if not re.fullmatch(r"https://[A-Za-z0-9.-]+(?::[0-9]{1,5})?", origin):
    raise SystemExit("UNRELEASED_API_URL must be an HTTPS origin without a path")
p = Path("tweak/Sources/Redesigned/Own/OwnLists.m")
s = p.read_text()
if s.count("https://unreleased.invalid") != 1:
    raise SystemExit("Missing Unreleased URL placeholder")
p.write_text(s.replace("https://unreleased.invalid", origin))
PYAPI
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

# --- Xcode check ---
xcodebuild -version
sdk=$(xcrun --sdk iphoneos --show-sdk-version)
python3 -c 'import sys; sys.exit(0 if tuple(map(int,sys.argv[1].split(".")[:2])) >= (26,5) else "Select Xcode with iOS SDK 26.5 or later")' "$sdk"
test "$(uname -m)" = arm64

# --- Spotify app ---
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

# --- Build tools ---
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

# --- Rust ---
if ! command -v rustup >/dev/null; then
  curl -fsSL --proto '=https' https://sh.rustup.rs -o "$root/rust-init.sh"
  sh "$root/rust-init.sh" -y --profile minimal --default-toolchain stable --no-modify-path
fi
rustup toolchain install stable --profile minimal
export RUSTUP_TOOLCHAIN=stable
rustup target add aarch64-apple-ios
rustc --version
cargo --version

# --- Go ---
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

# --- Splash screen ---
splash() {
  local made="$root/splash/RetrineLaunch.storyboardc"
  rm -rf "$root/splash"
  mkdir -p "$root/splash"
  if xcrun ibtool --errors --warnings --output-format human-readable-text --target-device iphone --target-device ipad \
      --minimum-deployment-target 16.1 --compile "$made" plist/RetrineLaunch.storyboard && python3 - "$made" <<'PY'
import pathlib, struct, sys
made = pathlib.Path(sys.argv[1])
views = list(made.glob("*-view-*.nib"))
data = views[0].read_bytes() if len(views) == 1 and views[0].is_file() else b""
good = (made / "Info.plist").is_file() and b"uxvifyLaunch" in data and data.count(struct.pack("<f", 18 / 255)) == 3 and struct.pack("<f", 1.0) in data
sys.exit(0 if good else 1)
PY
  then
    rm -rf plist/RetrineLaunch.storyboardc
    cp -R "$made" plist/RetrineLaunch.storyboardc
    echo "Splash screen with the uxvify logo"
  else
    echo "The logo splash screen did not compile, so this build keeps the plain dark one"
  fi
}

# --- Build ---
build() { splash; make release IPA=ipa/spotify.ipa PIXIE=1 CLOVER=1 WIREGUARD=1 NO_PLUGINS=0 PREBUILT=; }
if ! build; then
  [ "$tag" != "$made_for" ] || { echo "Build failed" >&2; exit 1; }
  echo "Retrine $tag does not build with the patch. Building $made_for instead."
  git clean -qfdx -e '*.ipa'
  use_release "$made_for" || exit 1
  install_go
  build || { echo "Build failed" >&2; exit 1; }
fi

# --- Check and hand over ---
python3 - <<'PY'
from pathlib import Path
import os, plistlib, zipfile, shutil
files=list(Path("out").glob("*.ipa"))
if len(files)!=1: raise SystemExit("Expected one release IPA")
with zipfile.ZipFile(files[0]) as z:
    names=z.namelist()
    libs=[n for n in names if n.endswith("/Frameworks/spotifyglass.dylib") and n.count("/")==3]
    if len(libs)!=1: raise SystemExit("Expected exactly one main uxvify library")
    binary=z.read(libs[0])
    for marker in ("SGRUnreleasedAlbum","SGRFileProbe","SGAppleMusicLook","SGRSongWash","SGRArtistAboutSheet","SGAudioQualityChoice","SGRAccountBar","SGRLibraryCategoryRow","SGRMixHero","SGRExplorePage","SGRDiscoverCard","SGRDiscoverFeed","SGRDiscoverPlayer","SGRDiscoverLine","SGROwnCodeController","SGRDiscoverBar","SGRLandscapeShade","SGRDiscoverFluid","uxvify:dj","The logo draws itself while your music loads","SGRSoundPage","SGROwnPage","SGRBarFluidView","SGRLiveArtwork","SGROwnSongLine","SGROwnSearchPage","SGROwnMirrorPage","SGROwnRecentsPage","SGROwnUpdatesPage","SGROwnPlaylistsPage","SGROwnProfilePage","SGROwnAccountController","SGSpotifySettingsPage","SGROwnFrame","SGWelcomeController","SGROwnGallery","SGRFadeLeft","SGSpotifyEntry","spotifyglass.redesign.own","SGRSettingsField","SGRMixSearchField","Search all settings","≈160 kbps","≈320 kbps"):
        if not any(marker.encode(enc) in binary for enc in ("utf-8","utf-16le","utf-16be")):
            raise SystemExit("Missing compiled feature: "+marker+". Replace both Music.patch and build.sh.")
    print("Verified in the packaged app: Apple Music UI, song colours, account and artist sheets, Library page, quality picker and every uxvify setting")
    for part in ("/spotifyglass.dylib","/libsgwg.dylib","/Retrine.bundle/CloverShaders/","/SpotifyGlassLiveActivity.appex/","/OpenInRetrine.appex/","/OpenInRetrineSafari.appex/","/uxvify@3x.png","/uxvifyLaunch@3x.png","/SGIcon_Neon_Pink@3x.png"):
        if not any(part in n for n in names): raise SystemExit("Missing release component: "+part)
    info=plistlib.loads(z.read(next(n for n in names if n.count("/")==2 and n.endswith(".app/Info.plist"))))
    if info["CFBundleIdentifier"]!=os.environ["BUNDLE_ID"] or info["CFBundleDisplayName"]!=os.environ["DISPLAY_NAME"]: raise SystemExit("The app did not get its own name and ID")
    print("Named "+info["CFBundleDisplayName"]+", ID "+info["CFBundleIdentifier"])
    if z.testzip(): raise SystemExit("Output CRC failure")
dest=Path("../deliver")
dest.mkdir(exist_ok=True)
shutil.copyfile(files[0],dest/(os.environ["APP_NAME"]+".ipa"))
PY
