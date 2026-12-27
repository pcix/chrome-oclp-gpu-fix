#!/bin/bash
# Patch (or restore) the helpers that host the GPU process in Chromium-based
# browsers (Google Chrome, Brave, ...) and opted-in Electron apps (see
# electron.sh) so they load liblegacymetalshim.dylib.
#
# Only the GPU-hosting helper bundles are touched. The browser executable and
# its framework keep the vendor's signature; each patched helper is re-signed
# ad hoc. Original helper bundles are backed up once per browser version and
# restored verbatim by --uninstall.
#
# Usage: patch.sh [--uninstall] [--quiet] [path/to/Browser.app ...]
#   With no app paths, every supported browser found in /Applications is handled,
#   plus the Electron apps listed by electron.sh.
#
# Safe to run while the browser is open: the helper executable is swapped with
# an atomic rename, and an already-patched version is skipped. The change takes
# effect the next time the browser starts.
set -euo pipefail

SUPPORT="${LEGACYMETAL_HOME:-$HOME/Library/Application Support/LegacyMetalShim}"
LIBDIR="${LEGACYMETAL_LIBDIR:-$SUPPORT/lib}"
BACKUP="${LEGACYMETAL_BACKUP:-$SUPPORT/backup}"
SHIM="$LIBDIR/liblegacymetalshim.dylib"
LAUNCHER="$LIBDIR/gpu_launcher"

# Browsers picked up automatically when no app path is given.
KNOWN_APPS=(
  "Google Chrome" "Google Chrome Beta" "Google Chrome Dev" "Google Chrome Canary"
  "Brave Browser" "Brave Browser Beta" "Brave Browser Nightly"
  "Microsoft Edge" "Microsoft Edge Beta" "Microsoft Edge Dev" "Microsoft Edge Canary"
  "Opera" "Opera Beta" "Opera Developer"
  "Vivaldi" "Vivaldi Snapshot"
  "Chromium" "Yandex"
)
# Helper variants that can host --type=gpu-process (prefixed with the product name).
HELPER_SUFFIXES=("Helper (GPU)" "Helper (Aperitif)" "Helper (Aperitif GPU)")

MODE=install
QUIET=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --uninstall) MODE=uninstall ;;
    --quiet) QUIET=1 ;;
    -*) echo "unknown option $1" >&2; exit 64 ;;
    *) break ;;
  esac
  shift
done

# Electron apps are opt-in: scripts/electron.sh adds them to this list.
ELECTRON_LIST="$SUPPORT/electron-apps.txt"
# Electron 44 is the first release on Chromium 152, which dropped the OpenGL backend.
# Older Electron apps still work on OpenGL, and the shim would push them onto Metal.
MIN_ELECTRON=44

APPS=("$@")
if [[ ${#APPS[@]} -eq 0 ]]; then
  for name in "${KNOWN_APPS[@]}"; do
    [[ -d "/Applications/$name.app" ]] && APPS+=("/Applications/$name.app")
  done
  if [[ -f "$ELECTRON_LIST" ]]; then
    while IFS= read -r app; do
      [[ -n "$app" && -d "$app" ]] && APPS+=("$app")
    done <"$ELECTRON_LIST"
  fi
fi

log() { [[ $QUIET == 1 ]] || echo "$@"; }
stamp() { date "+%Y-%m-%d %H:%M:%S"; }
# Ad-hoc sign; show real errors but not codesign's routine "replacing existing signature".
sign() {
  local out
  if ! out="$(codesign --force --sign - "$@" 2>&1)"; then
    echo "codesign failed for ${*: -1}:" >&2
    echo "$out" | grep -v "replacing existing signature" >&2
    return 1
  fi
}

if [[ ${#APPS[@]} -eq 0 ]]; then
  log "no supported browser found in /Applications"
  exit 0
fi

BUILD_ID=""
if [[ $MODE == install ]]; then
  [[ -f "$SHIM" && -f "$LAUNCHER" ]] || { echo "shim not installed in $LIBDIR (run install.sh)" >&2; exit 1; }
  BUILD_ID="$(cat "$SHIM" "$LAUNCHER" | shasum -a 256 | cut -c1-16)"
fi

# v1.0.0 kept Chrome backups directly under $BACKUP/<version>; move them under
# $BACKUP/Google Chrome/ so every browser has its own folder.
shopt -s nullglob
for old in "$BACKUP"/[0-9]*.[0-9]*; do
  [[ -d "$old" ]] || continue
  mkdir -p "$BACKUP/Google Chrome"
  mv "$old" "$BACKUP/Google Chrome/"
done

changed=0

# Electron apps: the GPU process may run in "<App> Helper" or "<App> Helper (GPU)".
# The original executable moves to Contents/Resources/ under its own name (Electron
# finds its other helpers from that name), and the launcher takes its place.
patch_electron() {
  local app="$1"
  local fw="$app/Contents/Frameworks/Electron Framework.framework"
  local appname version major
  appname="$(basename "$app" .app)"
  version="$(defaults read "$fw/Resources/Info.plist" CFBundleVersion 2>/dev/null || true)"
  major="${version%%.*}"
  if [[ ! "$major" =~ ^[0-9]+$ ]]; then
    log "skip $app: unknown Electron version"
    return
  fi

  local bundle name macos exe real saved marker ents
  for bundle in "$app"/Contents/Frameworks/*" Helper.app" "$app"/Contents/Frameworks/*" Helper (GPU).app"; do
    [[ -d "$bundle" ]] || continue
    name="$(basename "$bundle" .app)"
    macos="$bundle/Contents/MacOS"
    exe="$macos/$name"
    real="$bundle/Contents/Resources/$name"
    saved="$BACKUP/$appname/electron-$version/$name.app"
    marker="$BACKUP/$appname/electron-$version/$name.patched"

    if [[ $MODE == uninstall ]]; then
      [[ -f "$real" && -f "$macos/liblegacymetalshim.dylib" ]] || continue
      if [[ -d "$saved" ]]; then
        rm -rf "$bundle.restore" && ditto "$saved" "$bundle.restore"
        rm -rf "$bundle" && mv "$bundle.restore" "$bundle"
        echo "$(stamp) restored $appname (Electron $version)/$name (original signature)"
      else
        mv -f "$real" "$exe"
        rm -f "$macos/liblegacymetalshim.dylib"
        sign "$bundle"
        echo "$(stamp) restored $appname (Electron $version)/$name (no backup; reinstall the app for its original signature)"
      fi
      rm -f "$marker"
      changed=1
      continue
    fi

    if ((major < MIN_ELECTRON)); then
      log "skip $appname: Electron $version still has the OpenGL backend and works without this patch"
      return
    fi

    if [[ -f "$real" && -f "$marker" && "$(cat "$marker")" == "$BUILD_ID" ]]; then
      continue
    fi

    if [[ ! -f "$real" ]]; then
      if [[ ! -d "$saved" ]]; then
        mkdir -p "$(dirname "$saved")"
        ditto "$bundle" "$saved"
      fi
      ents="$(mktemp)"
      codesign -d --entitlements - --xml "$exe" >"$ents" 2>/dev/null || true
      mkdir -p "$bundle/Contents/Resources"
      rm -f "$real.tmp"
      cp "$exe" "$real.tmp"
      xattr -c "$real.tmp"
      if [[ -s "$ents" ]]; then
        sign --entitlements "$ents" "$real.tmp"
      else
        sign "$real.tmp"
      fi
      rm -f "$ents"
      mv -f "$real.tmp" "$real"
    fi

    cp -f "$SHIM" "$macos/liblegacymetalshim.dylib.tmp"
    mv -f "$macos/liblegacymetalshim.dylib.tmp" "$macos/liblegacymetalshim.dylib"
    cp -f "$LAUNCHER" "$exe.tmp"
    mv -f "$exe.tmp" "$exe"
    xattr -cr "$bundle" 2>/dev/null || true
    sign "$bundle"
    mkdir -p "$(dirname "$marker")"
    echo "$BUILD_ID" >"$marker"
    echo "$(stamp) patched $appname (Electron $version)/$name"
    changed=1
  done
  [[ $MODE == install ]] && prune_backups "$BACKUP/$appname" '^electron-' "electron-$version"
  return 0
}

# Delete backups of versions that are no longer installed. Each browser update adds
# a new version folder (and a backup); Brave's helpers alone take about 60 MB per
# version, so stale backups would otherwise pile up. Uninstall only needs backups
# of versions that are still present.
prune_backups() {
  local dir="$1" keep_pattern="$2" d
  shift 2
  [[ -d "$dir" ]] || return 0
  for d in "$dir"/*/; do
    d="${d%/}"
    [[ "$(basename "$d")" =~ $keep_pattern ]] || continue
    local present=0 v
    for v in "$@"; do [[ "$(basename "$d")" == "$v" ]] && present=1; done
    if [[ $present == 0 ]]; then
      rm -rf "$d"
      log "removed backup of $(basename "$dir") $(basename "$d") (version no longer installed)"
    fi
  done
}

# Chromium major version of a browser framework version folder. Chrome, Brave and
# Edge use the Chromium version for the folder name; Opera (and browsers numbered
# below 100, like Vivaldi) use their own, so read the "Chrome/x.0.y.z" user-agent
# string embedded in the framework instead (highest one found).
chromium_major() {
  local vdir="$1" product="$2" version="$3" ua
  local major="${version%%.*}"
  if [[ "$product" != Opera* && "$major" =~ ^[0-9]+$ ]] && ((major >= 100)); then
    echo "$major"
    return
  fi
  ua="$(strings -n 14 "$vdir/$product Framework" 2>/dev/null |
    grep -oE 'Chrome/[0-9]{2,3}\.0\.[0-9]{4}\.[0-9]+' | sed 's#Chrome/##' | sort -t. -k1,1n | tail -1 || true)"
  if [[ -z "$ua" && "$product" == Vivaldi* ]]; then
    # Vivaldi has no "Chrome/" user-agent string in its framework, only the bare
    # Chromium version (e.g. 156.0.8078.164 in Vivaldi 8.3).
    ua="$(strings -n 12 "$vdir/$product Framework" 2>/dev/null |
      grep -oE '^1[0-9]{2}\.0\.[0-9]{4}\.[0-9]+$' | sort -t. -k1,1n | tail -1 || true)"
  fi
  echo "${ua%%.*}"
}

patch_app() {
  local app="$1"
  if [[ -d "$app/Contents/Frameworks/Electron Framework.framework" ]]; then
    patch_electron "$app"
    return
  fi
  local fwdir product
  fwdir=("$app"/Contents/Frameworks/*" Framework.framework")
  if [[ ${#fwdir[@]} -ne 1 ]]; then
    log "skip $app: Chromium framework not found"
    return
  fi
  product="$(basename "${fwdir[0]}" " Framework.framework")"

  # Backups are kept per app, not per framework: Chrome Beta/Dev/Canary use the same
  # "Google Chrome Framework" as Chrome (and Edge channels share theirs), so a shared
  # folder would let each channel prune the other's backups as "no longer installed".
  local appname bdir
  appname="$(basename "$app" .app)"
  bdir="$BACKUP/$appname"

  local vdir version suffix name bundle macos exe saved marker ents
  local installed=()
  for vdir in "${fwdir[0]}"/Versions/*/; do
    vdir="${vdir%/}"
    [[ -L "$vdir" ]] && continue  # "Current" symlink
    version="$(basename "$vdir")"
    installed+=("$version")
    local suffixes=("${HELPER_SUFFIXES[@]}")
    # Browsers without the Aperitif helpers (e.g. Opera) run the GPU process in the
    # generic "<product> Helper". Vivaldi and Yandex ship Aperitif helpers but can run
    # the GPU process in the generic one.
    if [[ ! -d "$vdir/Helpers/$product Helper (Aperitif).app" || "$product" == Vivaldi* || "$product" == Yandex ]]; then
      suffixes+=("Helper")
    fi
    if [[ $MODE == install ]]; then
      local cmajor
      cmajor="$(chromium_major "$vdir" "$product" "$version")"
      if [[ "$cmajor" =~ ^[0-9]+$ ]] && ((cmajor < 152)); then
        # Chromium < 152 still has the OpenGL backend and already uses the GPU.
        log "skip $appname $version: Chromium $cmajor still has the OpenGL backend and works without this patch"
        continue
      fi
    fi
    for suffix in "${suffixes[@]}"; do
      name="$product $suffix"
      bundle="$vdir/Helpers/$name.app"
      macos="$bundle/Contents/MacOS"
      exe="$macos/$name"
      [[ -f "$exe" ]] || continue
      saved="$bdir/$version/$name.app"
      marker="$bdir/$version/$name.patched"

      if [[ $MODE == uninstall ]]; then
        [[ -f "$exe.real" ]] || continue
        if [[ -d "$saved" ]]; then
          rm -rf "$bundle.restore" && ditto "$saved" "$bundle.restore"
          rm -rf "$bundle" && mv "$bundle.restore" "$bundle"
          echo "$(stamp) restored $appname $version/$suffix (original signature)"
        else
          mv -f "$exe.real" "$exe"
          rm -f "$macos/liblegacymetalshim.dylib"
          sign "$bundle"
          echo "$(stamp) restored $appname $version/$suffix (no backup; reinstall the browser for its original signature)"
        fi
        rm -f "$marker"
        changed=1
        continue
      fi

      # Already patched with the current shim build? Nothing to do.
      if [[ -f "$exe.real" && -f "$marker" && "$(cat "$marker")" == "$BUILD_ID" ]]; then
        continue
      fi

      if [[ ! -f "$exe.real" ]]; then
        if [[ ! -d "$saved" ]]; then
          mkdir -p "$(dirname "$saved")"
          ditto "$bundle" "$saved"
        fi
        ents="$(mktemp)"
        codesign -d --entitlements - --xml "$exe" >"$ents" 2>/dev/null || true
        rm -f "$exe.real.tmp"
        cp "$exe" "$exe.real.tmp"
        xattr -c "$exe.real.tmp"  # codesign refuses quarantine/FinderInfo xattrs (e.g. apps copied from a DMG)
        if [[ -s "$ents" ]]; then
          sign --entitlements "$ents" "$exe.real.tmp"
        else
          sign "$exe.real.tmp"
        fi
        rm -f "$ents"
        mv -f "$exe.real.tmp" "$exe.real"
      fi

      cp -f "$SHIM" "$macos/liblegacymetalshim.dylib.tmp"
      mv -f "$macos/liblegacymetalshim.dylib.tmp" "$macos/liblegacymetalshim.dylib"
      cp -f "$LAUNCHER" "$exe.tmp"
      mv -f "$exe.tmp" "$exe"  # atomic: new GPU processes get the launcher from here on
      xattr -cr "$bundle" 2>/dev/null || true
      sign "$bundle"
      mkdir -p "$(dirname "$marker")"
      echo "$BUILD_ID" >"$marker"
      echo "$(stamp) patched $appname $version/$suffix"
      changed=1
    done
  done
  if [[ $MODE == install && ${#installed[@]} -gt 0 ]]; then
    prune_backups "$bdir" '^[0-9]' "${installed[@]}"
  fi
}

# Up to v1.5.0 a side-by-side channel (e.g. Chrome Beta) stored its backups under
# the framework's product name ("Google Chrome"). Move them to the channel's own
# folder before any app prunes its backups, unless that version is also installed
# in the main app (then the backup belongs to the main app).
for app in "${APPS[@]}"; do
  fwdir=("$app"/Contents/Frameworks/*" Framework.framework")
  [[ ${#fwdir[@]} -eq 1 && "${fwdir[0]}" != *"/Electron Framework.framework" ]] || continue
  product="$(basename "${fwdir[0]}" " Framework.framework")"
  appname="$(basename "$app" .app)"
  [[ "$appname" != "$product" ]] || continue
  for vdir in "${fwdir[0]}"/Versions/*/; do
    vdir="${vdir%/}"
    [[ -L "$vdir" ]] && continue
    version="$(basename "$vdir")"
    if [[ -d "$BACKUP/$product/$version" && ! -d "$BACKUP/$appname/$version" &&
          ! -d "/Applications/$product.app/Contents/Frameworks/$product Framework.framework/Versions/$version" ]]; then
      mkdir -p "$BACKUP/$appname"
      mv "$BACKUP/$product/$version" "$BACKUP/$appname/$version"
    fi
  done
done

for app in "${APPS[@]}"; do
  if [[ -d "$app" ]]; then
    patch_app "$app"
  else
    echo "not found: $app" >&2
  fi
done

if [[ $MODE == uninstall ]]; then
  [[ $changed == 1 ]] || log "nothing to restore"
else
  [[ $changed == 1 ]] || log "nothing to change"
fi
