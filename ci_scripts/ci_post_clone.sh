#!/bin/sh
# Xcode Cloud runs this after cloning, once per action, from inside ci_scripts/.
# See docs/Releasing.md, "Xcode Cloud".

set -e

# project.yml, Config/ and the generated project all live at the repository root.
cd "${CI_PRIMARY_REPOSITORY_PATH:-$(dirname "$0")/..}"

# The project is gitignored and generated from project.yml, so it has to exist before
# Xcode Cloud looks for the workflow's scheme. XcodeGen is pinned to the release the project
# is generated with locally, and checked against its hash; bump both together.
XCODEGEN_VERSION=2.49.0
XCODEGEN_SHA256=ae5598b33a19ad1e23e775d6648f97375c3529c970905f489358a21055b65e53
xcodegen_dir=$(mktemp -d)
curl --proto '=https' --tlsv1.2 -fsSL -o "$xcodegen_dir/xcodegen.zip" \
  "https://github.com/yonaskolb/XcodeGen/releases/download/$XCODEGEN_VERSION/xcodegen.zip"
echo "$XCODEGEN_SHA256  $xcodegen_dir/xcodegen.zip" | shasum -a 256 -c -
unzip -q "$xcodegen_dir/xcodegen.zip" -d "$xcodegen_dir"
"$xcodegen_dir/xcodegen/bin/xcodegen" generate

# The Rust engine the apps link. Xcode Cloud images have no Rust, so install a minimal one.
if ! command -v cargo >/dev/null; then
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain none
  . "$HOME/.cargo/env"
fi
Engine/build-apple.sh

# Last.fm credentials and SharePlay's relay come from the workflow's secret environment
# variables. The committed xcconfig leaves them empty and includes Config/Secrets.xcconfig if
# it exists, the same file a local release build uses. ci_pre_xcodebuild.sh stops an archive
# without them.
: > Config/Secrets.xcconfig
for name in TRACKS_LASTFM_API_KEY TRACKS_LASTFM_SECRET TRACKS_RELAY_HOST TRACKS_RELAY_KEY; do
  value=$(printenv "$name" || true)
  if [ -n "$value" ]; then
    printf '%s = %s\n' "$name" "$value" >> Config/Secrets.xcconfig
  else
    echo "$name not set; the build leaves it empty."
  fi
done
echo "Wrote Config/Secrets.xcconfig"
