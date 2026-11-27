#!/bin/bash
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
P="$ROOT/workdsh/apps/web/.test-runtime/preview/profiles/preview"
E="$ROOT/enterprise/preview/profiles/preview"
FAIL=0

ok() { printf 'ok: %s\n' "$*"; }
warn() { printf 'warn: %s\n' "$*" >&2; }
bad() { printf 'FAIL: %s\n' "$*" >&2; FAIL=1; }

pkg() {
    local label="$1" path="$2"
    if [ -f "$path" ]; then ok "$label"; else bad "missing $label: $path"; fi
}

version() {
    jq -r '.version // empty' "$1" 2>/dev/null || true
}

require_version() {
    local label="$1" path="$2" expected="$3" actual
    if [ ! -f "$path" ]; then bad "missing $label: $path"; return; fi
    actual="$(version "$path")"
    if [ "$actual" = "$expected" ]; then ok "$label $actual"; else bad "$label $actual (expected $expected)"; fi
}

if ! command -v jq >/dev/null 2>&1; then
    bad "jq is not installed"
    exit 1
fi

CURRENT_UID="$(id -u)"
PROFILE_OWNER="$(stat -c '%u' "$P/package.json" 2>/dev/null || true)"
if [ -n "$PROFILE_OWNER" ] && [ "$PROFILE_OWNER" != "$CURRENT_UID" ]; then
    bad "personal profile owner uid $PROFILE_OWNER != current uid $CURRENT_UID; run as the profile owner or chown it"
fi

require_version "personal dsh" "$P/node_modules/@deepseek-ai/dsh/package.json" "0.2.1-rc.5"
pkg "personal dshmarket" "$P/node_modules/dshmarket/package.json"
pkg "personal skillhub" "$P/node_modules/@cocofhu/skillhub/package.json"
pkg "personal skills plugin" "$P/node_modules/workdsh-plugin-skills/package.json"
pkg "personal profile switcher" "$P/node_modules/workdsh-profile-switcher/package.json"
pkg "personal workbenches" "$P/node_modules/workdsh-plugin-workbenches/package.json"
pkg "personal workdsh bundle" "$P/node_modules/workdsh-bundle/cordis.patch.yml"

if grep -q 'workdshWorkbenchTools' "$P/node_modules/workdsh-plugin-workbenches/dist/index.js" 2>/dev/null; then
    ok "workbench tool gate"
else
    bad "workbench tool gate missing from installed dist"
fi

if grep -q '{{cwd}}' "$P/node_modules/workdsh-bundle/cordis.patch.yml" 2>/dev/null; then
    bad "workdsh-bundle still contains {{cwd}}"
else
    ok "workdsh-bundle prompt variables"
fi

if jq -r '.dsh.profile.bundles[]?' "$P/package.json" 2>/dev/null | grep -qx 'workdsh-profile-switcher'; then
    if grep -q 'id: workdsh-profile-switcher' "$P/cordis.patch.yml" 2>/dev/null; then
        bad "workdsh-profile-switcher is both a bundle and a user-patch insert"
    else
        ok "workdsh-profile-switcher single representation"
    fi
else
    bad "workdsh-profile-switcher missing from dsh.profile.bundles"
fi

for port in 18000 18890 18010 17701; do
    if ss -ltnH "sport = :$port" 2>/dev/null | grep -q .; then
        ok "model dependency :$port"
    else
        warn "model dependency :$port is not listening"
    fi
done

if [ -d "$E" ]; then
    require_version "enterprise dsh" "$E/node_modules/@deepseek-ai/dsh/package.json" "0.2.1-rc.5"
    pkg "enterprise connection" "$E/node_modules/workdsh-enterprise-connection/package.json"
    pkg "enterprise identity" "$E/node_modules/workdsh-provider-identity-enterprise/package.json"
    pkg "enterprise workbenches" "$E/node_modules/workdsh-plugin-workbenches/package.json"
    pkg "enterprise univer" "$E/node_modules/dsh-univer-office/package.json"
    pkg "enterprise context" "$E/node_modules/billion-context/package.json"
    pkg "enterprise workdsh bundle" "$E/node_modules/workdsh-bundle/cordis.patch.yml"

    if grep -q 'workdshWorkbenchTools' "$E/node_modules/workdsh-plugin-workbenches/dist/index.js" 2>/dev/null; then
        ok "enterprise workbench tool gate"
    else
        bad "enterprise workbench tool gate missing from installed dist"
    fi

    if grep -q '{{cwd}}' "$E/node_modules/workdsh-bundle/cordis.patch.yml" 2>/dev/null; then
        bad "enterprise workdsh-bundle still contains {{cwd}}"
    else
        ok "enterprise workdsh-bundle prompt variables"
    fi
else
    warn "enterprise profile not installed at $E"
fi

if [ -f "$ROOT/enterprise/state/bridge.json" ]; then
    ok "enterprise bridge state present"
else
    warn "enterprise bridge state absent; login will create it"
fi

exit "$FAIL"
