#!/usr/bin/env bash
set -euo pipefail
set +x
root="$PWD"
: "${IPA_URL:?Add IPA_URL as a secret in the retrine group}"
case "$IPA_URL" in https://*) ;; *) echo "A private HTTPS download link is required"; exit 1;; esac
# Keep the link out of child process environments during checkout and compilation.
link="$IPA_URL"
unset IPA_URL PREBUILT GOROOT
# GitHub's /latest excludes prereleases. Sort published beta releases by publication time.
tag=$(python3 - <<'PY'
import json, re, subprocess
candidates = []
page = 1
while True:
    url = f"https://api.github.com/repos/oneulddu/Retrine/releases?per_page=100&page={page}"
    try:
        rows = json.loads(subprocess.check_output(["curl", "-q", "-fsSL", "--proto", "=https",
            "--retry", "3", "--max-time", "45", "-H", "Accept: application/vnd.github+json", url]))
    except (subprocess.CalledProcessError, ValueError):
        raise SystemExit("Cannot read Retrine releases. Check GitHub availability or rate limits and retry.")
    if not isinstance(rows, list):
        raise SystemExit("Unexpected response from GitHub releases")
    for row in rows:
        name = row.get("tag_name", "")
        if (not row.get("draft") and row.get("prerelease") and row.get("published_at")
                and re.fullmatch(r"v?\d+\.\d+\.\d+-beta\.\d+", name)):
            candidates.append((row["published_at"], row["id"], name))
    if len(rows) < 100:
        break
    page += 1
if not candidates:
    raise SystemExit("No published Retrine beta found. Refusing to substitute another release.")
print(max(candidates)[2])
PY
)
echo "Selected Retrine $tag"
fetch_rev() {
  git init -q "$1"
  git -C "$1" fetch -q --depth 1 "$2" "$3"
  git -C "$1" checkout -q --detach FETCH_HEAD
  test "$(git -C "$1" rev-parse HEAD)" = "$3"
}
git init -q src
cd src
git fetch -q --depth 1 https://github.com/oneulddu/Retrine.git "refs/tags/$tag"
git checkout -q --detach FETCH_HEAD
echo "Retrine commit $(git rev-parse HEAD)"
if [ "$(tr -d '[:space:]' < version.txt)" != "${tag#v}" ]; then
  echo "Release version disagrees with $tag. Stopping." >&2
  exit 1
fi
if ! git apply --check ../Music.patch; then
  echo "Music.patch does not apply to $tag. Update the patch before rebuilding." >&2
  exit 1
fi
git apply ../Music.patch
git diff --check
grep -qs '@interface SGRLibraryCategoryRow' tweak/Sources/Redesigned/Library/LibraryCategories.x || { echo "Upload the Music.patch that belongs to this build.sh"; exit 1; }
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
gov=$(awk '$1=="go"{print $2;exit}' WireGuard/go.mod)
[[ "$gov" =~ ^[0-9]+[.][0-9]+[.][0-9]+$ ]] || { echo "Invalid Go version in WireGuard/go.mod" >&2; exit 1; }
export GOTOOLCHAIN=local
if ! command -v go >/dev/null || [ "$(go env GOVERSION)" != "go$gov" ]; then
  file="go$gov.darwin-arm64.tar.gz"
  curl -fsSL 'https://go.dev/dl/?mode=json&include=all' -o "$root/go.json"
  sha=$(python3 -c 'import json,sys; print(next(f["sha256"] for r in json.load(open(sys.argv[1])) for f in r["files"] if f["filename"]==sys.argv[2]))' "$root/go.json" "$file")
  curl -fsSL "https://go.dev/dl/$file" -o "$root/$file"
  (cd "$root" && echo "$sha  $file" | shasum -a 256 -c - && tar -xzf "$file")
  export PATH="$root/go/bin:$PATH"
fi
test "$(go env GOVERSION)" = "go$gov"
go version
make release IPA=ipa/spotify.ipa PIXIE=1 CLOVER=1 WIREGUARD=1 NO_PLUGINS=0 PREBUILT=
python3 - <<'PY'
from pathlib import Path
import zipfile, shutil
files=list(Path("out").glob("*.ipa"))
if len(files)!=1: raise SystemExit("Expected one release IPA")
with zipfile.ZipFile(files[0]) as z:
    names=z.namelist()
    libs=[n for n in names if n.endswith("/Frameworks/spotifyglass.dylib") and n.count("/")==3]
    if len(libs)!=1: raise SystemExit("Expected exactly one main Retrine library")
    binary=z.read(libs[0])
    for marker in ("SGAppleMusicLook","SGAppleMusicRow","SGRAccountBar","SGRLibraryCategoryRow","SGRRadioMusicPage","≈160 kbps","≈320 kbps","SGRFirstInstallPremiumDefault"):
        if not any(marker.encode(enc) in binary for enc in ("utf-8","utf-16le","utf-16be")):
            raise SystemExit("Missing compiled feature: "+marker+". Replace both Music.patch and build.sh.")
    print("Verified in the packaged app: Apple Music UI, its settings row, account sheet, Library and Radio pages, numeric badge and first-install defaults")
    for part in ("/spotifyglass.dylib","/libsgwg.dylib","/Retrine.bundle/CloverShaders/","/SpotifyGlassLiveActivity.appex/","/OpenInRetrine.appex/","/OpenInRetrineSafari.appex/","/SGIcon_"):
        if not any(part in n for n in names): raise SystemExit("Missing release component: "+part)
    if z.testzip(): raise SystemExit("Output CRC failure")
dest=Path("../deliver")
dest.mkdir(exist_ok=True)
shutil.copyfile(files[0],dest/("AppleMusicUI-"+files[0].name))
PY
