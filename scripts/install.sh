#!/bin/sh
# Installs or updates DoBear.
#   curl -fsSL https://dobear.app/install.sh | sh
# It downloads DoBear from dobear.app, or from GitHub if that is slow, checks the file is the published one, puts DoBear.app in Applications and opens it.
# No sudo, nothing else is installed, and your planner is never touched.
set -eu
version="1.0.10"
# scripts/package.sh writes the checksum of the zip it makes here.
sha256="1e57123720cb9187f3eaf9d12e893f18ce34062f447058b61ab135b02ee70853"
url="${DOBEAR_URL:-https://dobear.app/DoBear-$version.zip?from=terminal}"
backup="${DOBEAR_BACKUP_URL:-https://github.com/5parks-stack/dobear/releases/download/v$version/DoBear-$version.zip}"

# Everything runs from main, so a download that is cut short does nothing.
main() {
  fail() { echo "DoBear wasn't installed: $1" >&2; exit 1; }
  [ "$(uname -s)" = Darwin ] || fail "it needs a Mac."
  major=$(sw_vers -productVersion | cut -d. -f1)
  [ "$major" -ge 15 ] || fail "it needs macOS 15 or later. This Mac has $(sw_vers -productVersion)."
  if [ -z "${DOBEAR_DIR:-}" ] && pgrep -xq DoBear; then fail "DoBear is open. Quit it, then run this again."; fi

  apps="${DOBEAR_DIR:-/Applications}"
  if [ ! -w "$apps" ]; then apps="$HOME/Applications"; mkdir -p "$apps"; fi
  # Work beside the destination, so the final move is instant and can't stop half-way.
  tmp=$(mktemp -d "$apps/.dobear-install.XXXXXX") || fail "can't write to $apps."
  # Stopped between taking the old version out and putting the new one in: the old one goes back first.
  tidy() {
    if [ -e "$tmp/old.app" ] && [ ! -e "$apps/DoBear.app" ]; then
      mv "$tmp/old.app" "$apps/DoBear.app" || { echo "Your old DoBear is in $tmp/old.app" >&2; return; }
    fi
    rm -rf "$tmp"
  }
  trap tidy EXIT
  trap 'exit 1' HUP INT TERM

  echo "Downloading DoBear ${version}..."
  got=0
  get() {
    rm -f "$tmp/DoBear.zip"
    curl -fL --connect-timeout 15 --progress-bar -o "$tmp/DoBear.zip" "$@" || return 1
    got=1
    [ "$(shasum -a 256 "$tmp/DoBear.zip" | cut -d' ' -f1)" = "$sha256" ]
  }
  # Under 300 KB a second for 10 seconds counts as slow. The last try has no limit, for slow connections.
  if ! get --speed-limit 300000 --speed-time 10 "$url"; then
    echo "That was slow or didn't work. Trying GitHub..."
    if ! get "$backup"; then
      echo "Trying dobear.app again..."
      if ! get "$url"; then
        [ "$got" = 0 ] || fail "the download doesn't match the published checksum."
        fail "the download didn't work. Check your connection and try again."
      fi
    fi
  fi
  echo "Checksum matches."
  ditto -xk "$tmp/DoBear.zip" "$tmp/new" || fail "the download couldn't be unpacked."
  codesign --verify --strict "$tmp/new/DoBear.app" 2>/dev/null || fail "the app is damaged."

  if [ -e "$apps/DoBear.app" ]; then mv "$apps/DoBear.app" "$tmp/old.app" || fail "the old version couldn't be replaced."; fi
  mv "$tmp/new/DoBear.app" "$apps/DoBear.app" || fail "it couldn't be moved to $apps."
  echo "DoBear is in $apps."
  [ -n "${DOBEAR_NO_OPEN:-}" ] || open "$apps/DoBear.app"
}
main
