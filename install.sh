#!/usr/bin/env bash
# Veil installer for macOS and Linux. Open source: https://github.com/trbrnt/Veil
#
# Run it in a terminal:
#     curl -fsSL https://trbrnt.github.io/Veil/install.sh | bash
#
# It connects to your TV over Wi-Fi (Android's wireless or network debugging), installs the latest official
# Veil release from GitHub, and sets it up. It asks before every change on the TV, saves the TV's own
# settings first so everything can be undone, and offers "Remove Veil" in the same menu.
# Nothing is installed on this computer except a folder with Google's adb tool and your backups:
#     ~/.veil-installer
#
# For testing a specific release: VEIL_VERSION=3.0.0 before "bash".
# For testing a local build: VEIL_APK=/path/to/veil.apk (installed instead of downloading).

set -u
REPO="trbrnt/Veil"
PKG="dev.veil.launcher"
DIR="$HOME/.veil-installer"
ADB="$DIR/platform-tools/adb"
A11Y="$PKG/$PKG.HomeButtonService"
SERIAL=""

c() { printf '\033[%sm' "$1"; }
say() { printf '  %s\n' "$*"; }
step() { printf '\n  %s%s%s\n' "$(c 36)" "$*" "$(c 0)"; }
ok() { printf '  %s[ok]%s %s\n' "$(c 32)" "$(c 0)" "$*"; }
warn() { printf '  %s[!]%s %s\n' "$(c 33)" "$(c 0)" "$*"; }
fail() { printf '\n  %s[x]%s %s\n\n' "$(c 31)" "$(c 0)" "$*"; [ -x "$ADB" ] && "$ADB" kill-server >/dev/null 2>&1; exit 1; }
# The script itself comes in through the pipe, so answers are read from the keyboard.
ask() { local a; printf '  %s ' "$1" > /dev/tty; IFS= read -r a < /dev/tty; printf '%s' "$a" | tr -d '[:space:]' ; }
ask_raw() { local a; printf '  %s ' "$1" > /dev/tty; IFS= read -r a < /dev/tty; printf '%s' "$a"; }
yesno() { # yesno "question" [default y|n]
    local d="${2:-y}" a hint="Y/n"; [ "$d" = n ] && hint="y/N"
    a=$(ask "$1 [$hint]")
    [ -z "$a" ] && a="$d"
    case "$a" in [yYjJ]*) return 0 ;; *) return 1 ;; esac
}
sh_tv() { "$ADB" -s "$SERIAL" shell "$1" 2>&1 | tr -d '\r'; }
# Runs a command with a time limit (macOS has no "timeout"): prints its output, then TIMEOUT if it was stopped.
# adb can wait forever, for example on a wrong pairing code.
run_to() {
    local secs="$1" out pid i=0; shift
    out=$(mktemp)
    "$@" > "$out" 2>&1 &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$i" -ge $((secs * 5)) ]; then
            kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
            cat "$out"; rm -f "$out"; echo "TIMEOUT"; return 124
        fi
        sleep 0.2; i=$((i + 1))
    done
    wait "$pid" 2>/dev/null
    cat "$out"; rm -f "$out"
}
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }

get_adb() {
    [ -x "$ADB" ] && return
    local os; case "$(uname -s)" in Darwin) os=darwin ;; Linux) os=linux ;; *) fail "Unsupported system: $(uname -s)" ;; esac
    if [ "$os" = linux ] && [ "$(uname -m)" != x86_64 ]; then fail "Google's adb for Linux only runs on x86_64 computers."; fi
    step "Downloading Google's Android platform tools (adb, about 7 MB)..."
    mkdir -p "$DIR"
    curl -fsSL "https://dl.google.com/android/repository/platform-tools-latest-$os.zip" -o "$DIR/pt.zip" || fail "Download failed"
    (cd "$DIR" && unzip -qo pt.zip && rm pt.zip) || fail "Couldn't unpack adb"
    ok "adb is ready (in $DIR)"
}

find_mdns() { "$ADB" mdns services 2>/dev/null | tr -d '\r' | grep "$1" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+:[0-9]+' | head -1; }

wait_authorized() {
    say "Look at the TV: if it asks 'Allow debugging?', tick 'Always allow' and choose Allow."
    local i; for i in $(seq 1 60); do
        [ "$("$ADB" -s "$1" get-state 2>/dev/null | tr -d '\r')" = device ] && return 0
        sleep 2
    done
    return 1
}

connect_tv() {
    step "Connecting to the TV"
    say "On the TV, open Settings and find Developer options (often under System or Device Preferences)."
    say "If you don't see it: Settings > System > About, then click 'Build' (or 'Android TV OS build') 7 times."
    echo
    local target ip pair code out found i
    if yesno "Does Developer options have 'Wireless debugging'?"; then
        echo
        say "On the TV: Wireless debugging > turn it on > 'Pair device with pairing code'. Keep that screen open."
        ask_raw "Press Enter when the TV shows a pairing code" >/dev/null
        "$ADB" start-server >/dev/null 2>&1
        pair=""; for i in 1 2 3 4 5 6 7 8; do pair=$(find_mdns tls-pairing); [ -n "$pair" ] && break; sleep 1; done
        if [ -n "$pair" ]; then ok "Found the TV at $pair"; else pair=$(ask "Type the IP address and port shown on the TV (like 192.168.x.x:37123)"); fi
        # A wrong code isn't the end: up to three tries.
        i=1
        while :; do
            code=$(ask "Type the 6-digit pairing code shown on the TV")
            out=$(run_to 20 "$ADB" pair "$pair" "$code")
            echo "$out" | grep -q "Successfully paired" && break
            [ "$i" -ge 3 ] && fail "Pairing didn't work. On the TV, open 'Pair device with pairing code' again and run the installer again."
            warn "That code didn't work. Check the code on the TV (it changes if the pairing screen was reopened)."
            found=$(find_mdns tls-pairing); [ -n "$found" ] && pair="$found"   # reopened screen = new port
            i=$((i + 1))
        done
        ok "Paired"
        ip="${pair%%:*}"; target=""
        for i in $(seq 1 10); do found=$(find_mdns tls-connect); case "$found" in "$ip":*) target="$found"; break ;; esac; sleep 1; done
        if [ -z "$target" ]; then
            say "On the TV, go back to the Wireless debugging screen: it shows 'IP address & Port'."
            target=$(ask "Type that IP address and port (like $ip:41234)")
        fi
    else
        echo
        say "Turn on 'USB debugging' or 'Network debugging' (some TVs call it 'ADB debugging')."
        say "The TV's IP address is under Settings > Network (like 192.168.x.x)."
        ip=$(ask "Type the TV's IP address")
        target="$ip:5555"
    fi
    out=$(run_to 15 "$ADB" connect "$target")
    echo "$out" | grep -q "connected" || fail "Couldn't connect to $target ($out). Is the computer on the same network as the TV?"
    wait_authorized "$target" || fail "The TV didn't allow the connection. Run the installer again and choose Allow on the TV."
    SERIAL="$target"
    MODEL=$(sh_tv "getprop ro.product.model")
    SDK=$(sh_tv "getprop ro.build.version.sdk")
    ok "Connected to $MODEL (Android $(sh_tv 'getprop ro.build.version.release'))"
    [ "$SDK" -ge 28 ] 2>/dev/null || fail "Veil needs Android 9 or newer."
}

tv_id() { sh_tv "settings get secure android_id"; }

# The TV's own launcher (skipping Veil, setup/recovery screens and the fallback), for backups taken while an
# older Veil is already installed: "original settings" must never point back at Veil.
stock_home() {
    sh_tv "cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.HOME" |
        sed 's/^ *//' | grep -E '^[A-Za-z0-9_.]+/[A-Za-z0-9_.$]+$' | grep -v -F "$PKG" | grep -viE 'setup|recovery|fallback' | head -1
}

backup_tv() {
    local f; f="$DIR/tv-backup-$(tv_id).txt"
    if [ -f "$f" ]; then ok "The TV's original settings were saved earlier ($f)"; return; fi
    step "Saving the TV's current settings, so everything can be undone"
    local role="" act saver list on mode host stock
    [ "$SDK" -ge 29 ] && role=$(sh_tv "cmd role get-role-holders --user 0 android.app.role.HOME")
    act=$(sh_tv 'cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME' | tail -1)
    saver=$(sh_tv 'settings get secure screensaver_components')
    list=$(sh_tv 'settings get secure enabled_accessibility_services')
    on=$(sh_tv 'settings get secure accessibility_enabled')
    mode=$(sh_tv 'settings get global private_dns_mode')
    host=$(sh_tv 'settings get global private_dns_specifier')
    # An older Veil is already set up: record the TV's own values instead of Veil's.
    stock=$(stock_home)
    case "$role" in *"$PKG"*) [ -n "$stock" ] && role="${stock%%/*}" ;; esac
    case "$act" in *"$PKG"*) [ -n "$stock" ] && act="$stock" ;; esac
    case "$saver" in *"$PKG"*) saver=null ;; esac
    list=$(printf '%s' "$list" | tr ':' '\n' | grep -v -x -e "$A11Y" -e null -e '' | paste -sd: -)
    [ -z "$list" ] && { list=null; on=0; }
    if sh_tv "pm list packages $PKG" | grep -q "package:" && [ "$mode" = hostname ]; then
        case "$host" in *adguard-dns*|*nextdns*) mode=opportunistic; host=null ;; esac  # Veil's own ad blocking was on
    fi
    {
        echo "model=$MODEL"
        echo "home_role=$role"
        echo "home_activity=$act"
        echo "screensaver_components=$saver"
        echo "enabled_accessibility_services=$list"
        echo "accessibility_enabled=$on"
        echo "private_dns_mode=$mode"
        echo "private_dns_specifier=$host"
    } > "$f"
    ok "Saved to $f"
}

backup_value() { local f; f="$DIR/tv-backup-$(tv_id).txt"; [ -f "$f" ] && grep "^$1=" "$f" | head -1 | cut -d= -f2-; }

export_settings() {
    sh_tv "am broadcast -f 0x20 -n $PKG/.SettingsTransfer -a $PKG.EXPORT_SETTINGS" | grep -q "result=1" || return 1
    local f; f="$DIR/veil-settings-$(tv_id).json"
    sh_tv "cat /sdcard/Android/data/$PKG/files/veil-settings.json" > "$f"
    sh_tv "rm /sdcard/Android/data/$PKG/files/veil-settings.json" >/dev/null
    grep -q veilSettings "$f" || return 1
    echo "$f"
}

import_settings() {
    local b64; b64=$(base64 < "$1" | tr -d '\n')
    sh_tv "am broadcast -f 0x20 -n $PKG/.SettingsTransfer -a $PKG.IMPORT_SETTINGS --es b64 $b64" | grep -q "result=1"
}

install_veil() {
    local api json url sha name ver apk out settings=""
    if [ -n "${VEIL_APK:-}" ]; then
        [ -f "$VEIL_APK" ] || fail "VEIL_APK points to a file that doesn't exist: $VEIL_APK"
        apk="$VEIL_APK"; ver="(test file ${apk##*/})"
        warn "Installing a local test file instead of the GitHub release"
    else
    step "Getting the latest Veil from GitHub"
    if [ -n "${VEIL_VERSION:-}" ]; then api="https://api.github.com/repos/$REPO/releases/tags/v$VEIL_VERSION"
    else
        # The highest version among the published releases, betas included (drafts are never listed).
        local tag
        tag=$(curl -fsSL -H "Accept: application/vnd.github+json" "https://api.github.com/repos/$REPO/releases?per_page=20" |
            grep -o '"tag_name": *"v\{0,1\}[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*"' | sed 's/.*"\([^"]*\)"$/\1/' |
            awk -F. '{ m = $1; sub(/^v/, "", m); printf "%d %s\n", m * 10000 + $2 * 100 + $3, $0 }' | sort -n | tail -1 | cut -d' ' -f2)
        [ -n "$tag" ] || fail "There's no Veil release on GitHub yet (or GitHub couldn't be reached)."
        api="https://api.github.com/repos/$REPO/releases/tags/$tag"
    fi
    json=$(curl -fsSL -H "Accept: application/vnd.github+json" "$api") || fail "Couldn't reach GitHub"
    ver=$(printf '%s' "$json" | grep -o '"tag_name": *"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
    url=$(printf '%s' "$json" | grep -o '"browser_download_url": *"[^"]*\.apk"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
    sha=$(printf '%s' "$json" | grep -o '"digest": *"sha256:[0-9a-f]*"' | head -1 | sed 's/.*sha256:\([0-9a-f]*\)"$/\1/')
    [ -n "$url" ] || fail "The release has no APK file."
    name="${url##*/}"; apk="$DIR/$name"
    curl -fsSL "$url" -o "$apk" || fail "Download failed"
    if [ -n "$sha" ] && [ "$(sha256 "$apk")" != "$sha" ]; then rm -f "$apk"; fail "The download was damaged (checksum mismatch). Run the installer again."; fi
    ok "Downloaded Veil $ver (checksum verified)"
    fi

    backup_tv
    sh_tv "pm list packages $PKG" | grep -qx "package:$PKG" && say "Veil is already on this TV."
    yesno "Install Veil $ver on the TV now?" || fail "Stopped. Nothing was installed."

    step "Installing"
    out=$("$ADB" -s "$SERIAL" install -r "$apk" 2>&1)
    if echo "$out" | grep -qE "INSTALL_FAILED_UPDATE_INCOMPATIBLE|signatures do not match"; then
        warn "This TV has an older Veil that was built on another computer. It has to be removed first."
        if settings=$(export_settings); then ok "Saved its settings ($settings). Sign-ins and API keys are not copied: you'll reconnect them on your phone."
        else settings=""; warn "That Veil is too old to save its settings; you'll choose them again on your phone."; fi
        yesno "Remove the old Veil and install the official one?" || fail "Stopped. The old Veil is still installed."
        "$ADB" -s "$SERIAL" uninstall "$PKG" >/dev/null 2>&1
        out=$("$ADB" -s "$SERIAL" install "$apk" 2>&1)
        echo "$out" | grep -q Success || fail "Installing failed: $out"
        [ -n "$settings" ] && import_settings "$settings" && ok "Settings restored"
    elif echo "$out" | grep -q INSTALL_FAILED_VERSION_DOWNGRADE; then
        ok "This TV already has a newer Veil. Nothing to install."
    elif ! echo "$out" | grep -q Success; then
        fail "Installing failed: $out"
    fi
    ok "Veil $ver is installed"

    step "Setting Veil up (each step can be undone with 'Remove Veil')"
    sh_tv "pm grant $PKG android.permission.WRITE_SECURE_SETTINGS" >/dev/null
    sh_tv "pm grant $PKG android.permission.RECORD_AUDIO" >/dev/null
    sh_tv "appops set $PKG REQUEST_INSTALL_PACKAGES allow" >/dev/null
    sh_tv "cmd notification allow_listener $PKG/$PKG.MediaListener" >/dev/null
    ok "Permissions: ad blocking, music visualizer, now playing, updates"

    local list new; list=$(sh_tv "settings get secure enabled_accessibility_services")
    case "$list" in *"$A11Y"*) ;; *)
        if [ -z "$list" ] || [ "$list" = null ]; then new="$A11Y"; else new="$list:$A11Y"; fi
        sh_tv "settings put secure enabled_accessibility_services $new" >/dev/null ;;
    esac
    sh_tv "settings put secure accessibility_enabled 1" >/dev/null
    ok "Home button helper"

    [ "$SDK" -ge 29 ] && sh_tv "cmd role add-role-holder --user 0 android.app.role.HOME $PKG" >/dev/null
    sh_tv "cmd package set-home-activity --user 0 $PKG/.MainActivity" >/dev/null
    sh_tv "settings put secure screensaver_components $PKG/$PKG.VeilDream" >/dev/null
    ok "Home screen and screensaver"
    sh_tv "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME" | grep -q "$PKG" \
        || warn "This TV still opens its own home screen first. Veil takes over when you press Home (a short flash is normal)."
    # Open Veil on its phone setup screen (every install from here; Veil's own updates don't).
    sh_tv "am broadcast -f 0x20 -n $PKG/.SettingsTransfer -a $PKG.OPEN_SETUP" >/dev/null
    sh_tv "am start -a android.intent.action.MAIN -c android.intent.category.HOME" >/dev/null

    step "Done!"
    say "Veil is open on the TV. Scan the code on the screen with your phone to finish setting it up."
    say "Veil updates itself from now on. To remove it later, run this installer again and choose 'Remove Veil'."
    say "You can turn off Wireless/USB debugging on the TV now if you like; Veil doesn't need it."
}

remove_veil() {
    local f; f="$DIR/tv-backup-$(tv_id).txt"
    [ -f "$f" ] || warn "No saved settings for this TV on this computer. Veil will be removed and Android picks its defaults."
    yesno "Remove Veil from the TV and restore its original settings?" n || fail "Stopped. Nothing was changed."
    step "Restoring the TV"
    local v k
    if [ -f "$f" ]; then
        v=$(backup_value home_role); [ -n "$v" ] && [ "$SDK" -ge 29 ] && sh_tv "cmd role add-role-holder --user 0 android.app.role.HOME $v" >/dev/null
        v=$(backup_value home_activity); case "$v" in */*) sh_tv "cmd package set-home-activity --user 0 $v" >/dev/null ;; esac
        v=$(backup_value screensaver_components)
        if [ -n "$v" ] && [ "$v" != null ]; then sh_tv "settings put secure screensaver_components $v" >/dev/null; else sh_tv "settings delete secure screensaver_components" >/dev/null; fi
        for k in private_dns_mode private_dns_specifier; do
            v=$(backup_value $k)
            if [ -n "$v" ] && [ "$v" != null ]; then sh_tv "settings put global $k $v" >/dev/null; else sh_tv "settings delete global $k" >/dev/null; fi
        done
    fi
    local list left; list=$(sh_tv "settings get secure enabled_accessibility_services")
    left=$(printf '%s' "$list" | tr ':' '\n' | grep -v -x -e "$A11Y" -e null -e '' | paste -sd: -)
    if [ -n "$left" ]; then sh_tv "settings put secure enabled_accessibility_services $left" >/dev/null
    else sh_tv "settings delete secure enabled_accessibility_services" >/dev/null; sh_tv "settings put secure accessibility_enabled 0" >/dev/null; fi
    sh_tv "cmd notification disallow_listener $PKG/$PKG.MediaListener" >/dev/null
    "$ADB" -s "$SERIAL" uninstall "$PKG" >/dev/null 2>&1
    ok "Veil is removed and the TV's settings are back"
    sh_tv "am start -a android.intent.action.MAIN -c android.intent.category.HOME" >/dev/null
}

echo
printf '  %sveil.%s\n' "$(c 1)" "$(c 0)"
printf '  %sA calmer, private home screen for Android TV%s\n\n' "$(c 2)" "$(c 0)"
say "1) Install or update Veil"
say "2) Remove Veil and restore the TV"
CHOICE=$(ask "Choose 1 or 2")
case "$CHOICE" in 1|2) ;; *) fail "Please run it again and type 1 or 2." ;; esac
get_adb
connect_tv
if [ "$CHOICE" = 1 ]; then install_veil; else remove_veil; fi
"$ADB" kill-server >/dev/null 2>&1
echo
