#!/usr/bin/env bash
# kfiducia fork of AeroSpace (branch kf-stable: the v0.21.3-Beta release + drag-and-drop split):
# build, install, restart into, or release this checkout.
#
#   ./install-kf.sh                 build AeroSpace.app and install it to ~/Applications (dev loop;
#                                   the running AeroSpace is left alone)
#   ./install-kf.sh --restart       same, then restart into it, keeping each window's workspace
#   ./install-kf.sh --restart-only  restart into the installed ~/Applications/AeroSpace.app, no build
#   ./install-kf.sh --release       build app + CLI from a clean, pushed commit, tag it (signed) and
#                                   publish a GitHub release on kfiducia/AeroSpace. Prints the
#                                   url/hash to pin in nix-config (home/aerospace.nix), which installs
#                                   it on studio. Doesn't touch the running AeroSpace.
#
# The app keeps the bundle id `bobko.aerospace`, so Hammerspoon, the helper scripts and macOS
# Accessibility treat it as AeroSpace.
#
#   CODESIGN_IDENTITY=<name>   sign with this identity. Default: `aerospace-codesign-certificate`,
#                              else Kyle's "Apple Development" identity, else ad hoc ("-"). A real
#                              identity keeps macOS's Accessibility permission across rebuilds;
#                              ad hoc signing loses it on every rebuild.
set -euo pipefail
cd "$(dirname "$0")"

mode=install
case "${1:-}" in
    "") ;;
    --restart) mode=restart ;;
    --restart-only) mode=restart-only ;;
    --release) mode=release ;;
    *) echo "usage: $0 [--restart | --restart-only | --release]" >&2; exit 2 ;;
esac

app="$HOME/Applications/AeroSpace.app"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

find_cli() {
    local c
    for c in "$HOME/.local/bin/aerospace" /opt/homebrew/bin/aerospace /usr/local/bin/aerospace; do
        [ -x "$c" ] && { echo "$c"; return; }
    done
    echo "no aerospace CLI found" >&2
    return 1
}

# Restart into $app. AeroSpace keeps window→workspace placement only in memory, so save it first and
# put every window back once the new server answers (tile splits/sizes inside a workspace aren't kept).
restart_into_app() {
    local cli snapshot moved=0 focused= id ws
    cli=$(find_cli)
    snapshot="$PWD/.dev/layout-snapshot.txt"
    mkdir -p .dev
    if "$cli" list-windows --all --format '%{window-id} %{workspace}' > "$snapshot.tmp" 2>/dev/null; then
        echo "focused $("$cli" list-workspaces --focused)" >> "$snapshot.tmp"
        mv "$snapshot.tmp" "$snapshot"
        echo "Saved layout of $(($(wc -l < "$snapshot") - 1)) windows"
    else
        echo "AeroSpace isn't answering, so there's no layout to save" >&2
        rm -f "$snapshot"
    fi
    osascript -e 'quit app id "bobko.aerospace"' 2>/dev/null || true
    while pgrep -xq AeroSpace; do sleep 0.2; done
    open -g "$app" # by path: `open -a/-b` could pick another copy with the same bundle id
    for _ in $(seq 100); do "$cli" list-workspaces --focused > /dev/null 2>&1 && break; sleep 0.2; done
    sleep 2 # let the on-window-detected startup rules run first
    if [ -f "$snapshot" ]; then
        while read -r id ws; do
            if [ "$id" = focused ]; then focused=$ws; continue; fi
            "$cli" move-node-to-workspace --window-id "$id" "$ws" > /dev/null 2>&1 && moved=$((moved + 1))
        done < "$snapshot"
        [ -n "$focused" ] && "$cli" workspace "$focused" > /dev/null 2>&1
    fi
    echo "Running: $(ps -axo command= | grep -m1 '/AeroSpace.app/Contents/MacOS/AeroSpace$' || echo 'AeroSpace not found!')"
    echo "Restored $moved windows."
}

if [ "$mode" = restart-only ]; then
    [ -d "$app" ] || { echo "$app isn't installed" >&2; exit 1; }
    restart_into_app
    exit 0
fi

identity=${CODESIGN_IDENTITY:-}
if [ -z "$identity" ]; then
    identities=$(security find-identity -v -p codesigning)
    if grep -q '"aerospace-codesign-certificate"' <<< "$identities"; then
        identity=aerospace-codesign-certificate
    elif grep -q '"Apple Development: Kyle Fiducia' <<< "$identities"; then
        identity=$(grep -o '"Apple Development: Kyle Fiducia[^"]*"' <<< "$identities" | head -1 | tr -d '"')
    else
        identity=-
    fi
fi

upstream_version=$(git describe --tags --abbrev=0 --match 'v*' | sed 's/^v//; s/-.*//')
version="$upstream_version-kf.$(git rev-parse --short HEAD)"
dirty=$(git status --porcelain --untracked-files=no)

if [ "$mode" = release ]; then
    [ -z "$dirty" ] || { echo "Commit your changes first: a release is built from a clean checkout" >&2; exit 1; }
    git fetch -q origin
    [ "$(git rev-parse HEAD)" = "$(git rev-parse "@{upstream}" 2> /dev/null)" ] \
        || { echo "Push first: HEAD must equal its upstream branch" >&2; exit 1; }
    [ "$identity" != - ] || { echo "A release needs a real signing identity, not ad hoc" >&2; exit 1; }
else
    [ -z "$dirty" ] || version="$version-dirty"
fi

# Build like 0.21.3's build-release.sh, minus docs, shell completion and the brew cask.
# generate.sh writes the version, signing identity and git hash into tracked files; put back exactly
# those afterwards (never a blanket checkout: the default mode may run with uncommitted edits).
generated=(Sources/Common/versionGenerated.swift Sources/Common/gitHashGenerated.swift
    Sources/Cli/subcommandDescriptionsGenerated.swift xcode)
trap 'git checkout -q -- "${generated[@]}"' EXIT
rm -rf .release && mkdir .release
log="$PWD/.release/build.log"
echo "Building AeroSpace $version (signing identity: $identity). Log: .release/build.log"
{
    ./generate.sh --build-version "$version" --codesign-identity "$identity" --generate-git-hash
    (cd xcode && /usr/bin/xcrun xcodebuild clean build -scheme AeroSpace -destination "generic/platform=macOS" \
        -configuration Release -derivedDataPath .xcode-build)
    if [ "$mode" = release ]; then
        /usr/bin/swift build -c release --arch arm64 --arch x86_64 --product aerospace
    fi
} > "$log" 2>&1 || { tail -20 "$log" >&2; exit 1; }
cp -R xcode/.xcode-build/Build/Products/Release/AeroSpace.app .release/
codesign --verify --deep --strict .release/AeroSpace.app

if [ "$mode" = release ]; then
    # Ask swift where it put the build: the folder differs between toolchains
    cp "$(/usr/bin/swift build -c release --arch arm64 --arch x86_64 --product aerospace --show-bin-path)/aerospace" \
        .release/aerospace
    codesign --force --sign "$identity" .release/aerospace
    codesign --verify --strict .release/aerospace
    for bin in .release/AeroSpace.app/Contents/MacOS/AeroSpace .release/aerospace; do
        lipo -archs "$bin" | grep 'x86_64 arm64' > /dev/null || { echo "$bin isn't universal" >&2; exit 1; }
        strings "$bin" | grep -F "$(git rev-parse HEAD)" > /dev/null || { echo "$bin lacks the git hash" >&2; exit 1; }
    done
    name="AeroSpace-v$version"
    rm -rf ".release/$name" ".release/$name.zip"
    mkdir -p ".release/$name/bin"
    cp -R .release/AeroSpace.app ".release/$name/"
    cp .release/aerospace ".release/$name/bin/"
    # No xattrs/resource forks: ditto would store them as ._* files, which non-Apple unzip (nix's
    # fetchzip) writes out as real files inside the bundle, breaking the code signature's seal
    (cd .release && ditto -c -k --norsrc --noextattr --noqtn --noacl --keepParent "$name" "$name.zip")
    if [ -n "$(unzip -Z1 ".release/$name.zip" | grep '/\._' || true)" ]; then echo "The zip has ._* files" >&2; exit 1; fi
    tag="kf-v$version"
    git tag -s "$tag" -m "AeroSpace $version (kfiducia fork)"
    git push -q origin "$tag"
    repo=kfiducia/AeroSpace
    GH_TOKEN=$(gh auth token --user kfiducia) gh release create "$tag" ".release/$name.zip" -R "$repo" \
        --title "AeroSpace $version (kfiducia fork)" --notes "Built from $(git rev-parse HEAD) by install-kf.sh --release."
    url="https://github.com/$repo/releases/download/$tag/$name.zip"
    # The hash nix-config's pkgs.fetchzip expects (nix-prefetch-url --unpack hashes differently)
    # Retried: right after upload, GitHub can take a few seconds to serve the asset
    hash=
    for _ in 1 2 3 4 5 6; do
        hash=$(nix build --no-link --impure --expr \
            "(builtins.getFlake \"nixpkgs\").legacyPackages.\${builtins.currentSystem}.fetchzip { url = \"$url\"; hash = \"\"; }" \
            2>&1 | sed -n 's/^ *got: *//p' || true)
        [ -n "$hash" ] && break
        sleep 10
    done
    [ -n "$hash" ] || { echo "Couldn't compute the fetchzip hash of $url" >&2; exit 1; }
    echo
    echo "Released $url"
    echo "Pin it in nix-config home/aerospace.nix:"
    echo "  version = \"$version\";"
    echo "  hash = \"$hash\";"
    exit 0
fi

mkdir -p "$HOME/Applications"
rm -rf "$app.new"
cp -R .release/AeroSpace.app "$app.new"
# Swap in the new bundle. The previous one stays as .old.noindex (Spotlight skips it) for a rollback
if [ -d "$app" ]; then rm -rf "$app.old.noindex" && mv "$app" "$app.old.noindex"; fi
mv "$app.new" "$app"
"$lsregister" -f "$app"
echo "Installed $app ($version)."

if [ "$mode" = restart ]; then
    restart_into_app
else
    echo "Run ./install-kf.sh --restart-only to switch to it."
fi
