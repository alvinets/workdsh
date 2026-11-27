#!/bin/bash
# WorkDSH preview bootstrap launcher.
#
# Why this exists instead of just `pnpm preview`:
# 1. Fresh-machine bootstrap. apps/web/scripts/start-preview.mjs refuses to run
#    until preview:install has migrated the CLI ("Preview runtime is missing"), so
#    it cannot be the first command on a clean checkout. This installs, builds
#    and installs the Profile, then hands off to it.
# 2. dsh derives the "runtime version" that gates every profile bundle from
#    @deepseek-ai/dsh-app-boot's OWN package.json, and a bundle is skipped
#    SILENTLY unless its peerDependencies satisfy that version. A globally
#    `npm install -g @deepseek-ai/dsh` resolves the `^0.1.7-alpha.1` range up to
#    0.1.7-rc.2, so ITS app-boot reports rc.2 and every WorkDSH bundle is
#    dropped with nothing printed. Always go through the workspace's own CLI.
# 3. dsh-app-boot keeps `bootstrapIncludes` in MODULE state, so live settings
#    writes reload through whichever app-boot copy they resolve. If the Profile's
#    copy is not the same physical file the CLI booted with, the map is empty
#    and the write fails with "profile reload requires the root Include entry".
#    Symlink the Profile's copy at the CLI's so both share one instance.
#
# The apps relocation moved the pnpm workspace to apps/web; the repository root
# is the Desktop carrier and uses yarn, so every pnpm step runs in apps/web.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKDSH_DIR="$SCRIPT_DIR/.."
WEB_DIR="$WORKDSH_DIR/apps/web"
# Must honour the same override start-preview.mjs and install-preview.mjs honour.
# Otherwise setting it would version-check and link app-boot against one profile
# while the actual spawn ran against another.
PREVIEW_HOME="${WORKDSH_PREVIEW_HOME:-$WEB_DIR/.test-runtime/preview}"
PROFILE_DIR="$PREVIEW_HOME/profiles/preview"
LOG_DIR="$PREVIEW_HOME/logs"
# start-preview.mjs resolves the same override. Export it so the launcher's
# version check, the app-boot symlink, and the spawned child all use one Home;
# otherwise the child silently falls back to its own default.
export WORKDSH_PREVIEW_HOME="$PREVIEW_HOME"
export WORKDSH_PREVIEW_PORT=${WORKDSH_PREVIEW_PORT:-18989}
CLI="$WEB_DIR/node_modules/@deepseek-ai/dsh/lib/bin.js"

# Locate node without relying on PATH. ./start.sh is run under sudo, whose PATH
# has no node, so `node -e` failed and — because its stderr was discarded —
# reported the misleading "cannot resolve @deepseek-ai/dsh-app-boot".
NODE_BIN="$(command -v node || true)"
if [ -z "$NODE_BIN" ]; then
    for c in "$HOME"/.nvm/versions/node/v22.*/bin/node \
             /home/kzhy/.nvm/versions/node/v22.*/bin/node \
             /usr/local/bin/node /usr/local/miniforge3/bin/node /usr/bin/node; do
        [ -x "$c" ] && { NODE_BIN="$c"; break; }
    done
fi
if [ -z "$NODE_BIN" ]; then
    die "no node binary found (PATH, nvm, or the usual system locations)"
fi


log() { printf '%s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

[ -d "$WEB_DIR" ] || die "apps/web not found; this launcher expects the apps/web layout"

# ── stop the previous instance on this port only ──────────────────────────────
# Both spaces use --profile preview, so a cmdline sweep would kill the other.
if [ "${WORKDSH_PREVIEW_KEEP_RUNNING:-0}" != "1" ]; then
    port="$WORKDSH_PREVIEW_PORT"
    pids=()
    for pid in $(ss -tlnpH "sport = :$port" 2>/dev/null | grep -oE 'pid=[0-9]+' | cut -d= -f2 | sort -u); do
        pids+=("$pid")
    done
    if [ ${#pids[@]} -eq 0 ]; then
        for env_file in /proc/[0-9]*/environ; do
            [ -r "$env_file" ] || continue
            if tr '\0' '\n' < "$env_file" 2>/dev/null | grep -qx "WORKDSH_PREVIEW_PORT=$port"; then
                pid="${env_file#/proc/}"; pids+=("${pid%%/*}")
            fi
        done
    fi
    for pid in "${pids[@]}"; do
        ppid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
        kill -TERM "$pid" ${ppid:+"$ppid"} 2>/dev/null || true
    done
    for _ in $(seq 1 20); do
        alive=0
        for pid in "${pids[@]}"; do kill -0 "$pid" 2>/dev/null && alive=1; done
        [ "$alive" = 0 ] && break
        sleep 0.25
    done
    for pid in "${pids[@]}"; do kill -KILL "$pid" 2>/dev/null || true; done
    unset port pids pid ppid env_file alive
fi

# ── workspace dependencies (the CLI comes from here) ───────────────────────────
if [ ! -d "$WEB_DIR/node_modules" ]; then
    log "Installing Web workspace dependencies ..."
    (cd "$WEB_DIR" && corepack pnpm install --no-frozen-lockfile) || die "pnpm install failed"
fi

if [ ! -f "$WORKDSH_DIR/packages/bundle/dist/client.js" ]; then
    log "Building WorkDSH packages ..."
    (cd "$WEB_DIR" && corepack pnpm build) || die "pnpm build failed"
fi

# ── preview profile ───────────────────────────────────────────────────────────
if [ ! -d "$PROFILE_DIR/node_modules/@deepseek-ai/dsh" ]; then
    log "Installing preview profile (first run, this takes a while) ..."
    (cd "$WEB_DIR" && corepack pnpm preview:install) || die "preview:install failed"
fi

# Guard the one invariant the bundle gate depends on: the Profile must resolve the
# SAME dsh version as the workspace, otherwise every workdsh-* bundle is dropped.
WEB_DSH=$(python3 -c "import json;print(json.load(open('$WEB_DIR/node_modules/@deepseek-ai/dsh/package.json'))['version'])" 2>/dev/null)
PROFILE_DSH=$(python3 -c "import json;print(json.load(open('$PROFILE_DIR/node_modules/@deepseek-ai/dsh/package.json'))['version'])" 2>/dev/null)
if [ -z "$WEB_DSH" ] || [ -z "$PROFILE_DSH" ]; then
    die "cannot read dsh versions (web='$WEB_DSH' profile='$PROFILE_DSH')"
fi
if [ "$WEB_DSH" != "$PROFILE_DSH" ]; then
    die "dsh version mismatch: web=$WEB_DSH profile=$PROFILE_DSH
Run:  cd $WEB_DIR && corepack pnpm preview:install"
fi

mkdir -p "$PROFILE_DIR" "$LOG_DIR"

# ── share one app-boot module instance with the Profile ────────────────────────
BOOT_TARGET=$("$NODE_BIN" -e "
const {createRequire}=require('module');
const {realpathSync}=require('fs');
const r=createRequire(realpathSync('$CLI'));
process.stdout.write(r.resolve('@deepseek-ai/dsh-app-boot'));
" 2>/dev/null)
if [ -n "$BOOT_TARGET" ]; then
    BOOT_DIR=$(dirname "$BOOT_TARGET")
    PROFILE_BOOT="$PROFILE_DIR/node_modules/@deepseek-ai/dsh-app-boot"
    if [ ! -L "$PROFILE_BOOT" ] || [ "$(readlink -f "$PROFILE_BOOT")" != "$BOOT_DIR" ]; then
        rm -rf "$PROFILE_BOOT"
        ln -s "$BOOT_DIR" "$PROFILE_BOOT"
    fi
else
    die "cannot resolve @deepseek-ai/dsh-app-boot from the workspace CLI"
fi

# ── launch ────────────────────────────────────────────────────────────────────
# Hand the spawn itself to the workspace script so version parity, Profile
# normalisation and child supervision stay owned in one place.
log "Starting WorkDSH preview on port $WORKDSH_PREVIEW_PORT (dsh $WEB_DSH) ..."
(cd "$WEB_DIR" && exec "$NODE_BIN" scripts/start-preview.mjs)