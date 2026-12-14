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
#
# Install reports: after connecting, it asks whether to send one anonymous report when it's done (Yes is
# preselected; nothing is sent on No). The report holds the TV's brand, model and codename, the Android and
# Veil versions, "macos" or "linux", whether it worked (or the step and short code where it stopped) and a
# random number made up for this TV, so the same TV isn't counted twice. The list of TVs Veil is known to
# work on is read from GitHub. The receiving end is open source too: reports/ in the repository.

set -u
REPO="trbrnt/Veil"
PKG="dev.veil.launcher"
DIR="$HOME/.veil-installer"
ADB="$DIR/platform-tools/adb"
A11Y="$PKG/$PKG.HomeButtonService"
SERIAL=""
REPORTS="${VEIL_REPORTS:-https://veil-reports.veil-launcher.workers.dev}"
if [ -n "${VEIL_REPORTS:-}" ]; then TV_LIST="$VEIL_REPORTS/v1/tvs.tsv"; else TV_LIST="https://raw.githubusercontent.com/$REPO/data/tvs.tsv"; fi
REPORT=""      # "yes" once the person agreed to send the install report
STAGE=download; KIND=install; VER_SENT=test

c() { printf '\033[%sm' "$1"; }
say() { printf '  %s\n' "$*"; }
step() { printf '\n  %s%s%s\n' "$(c 36)" "$*" "$(c 0)"; }
ok() { printf '  %s[ok]%s %s\n' "$(c 32)" "$(c 0)" "$*"; }
warn() { printf '  %s[!]%s %s\n' "$(c 33)" "$(c 0)" "$*"; }
fail() {
    printf '\n  %s[x]%s %s\n\n' "$(c 31)" "$(c 0)" "$*"
    if [ "$REPORT" = yes ]; then
        local code res=failed
        case "$*" in
            *INSTALL_FAILED_*) code=$(printf '%s' "$*" | grep -oE 'INSTALL_FAILED_[A-Z_]+' | head -1) ;;
            Stopped*) code=said-no; res=stopped ;;
            *checksum*) code=checksum ;;
            *"no Veil release"*|*"no APK"*) code=no-release ;;
            "Installing failed"*) code=install-failed ;;
            *) code=failed ;;
        esac
        send_report "$res" "$code" false false && say "$(c 2)An anonymous report about this was sent, so it can be looked into.$(c 0)" && echo
    fi
    [ -x "$ADB" ] && "$ADB" kill-server >/dev/null 2>&1; exit 1
}
# The script itself comes in through the pipe, so answers are read from the keyboard.
ask() { local a; printf '  %s ' "$1" > /dev/tty; IFS= read -r a < /dev/tty; printf '%s' "$a" | tr -d '[:space:]' ; }
ask_raw() { local a; printf '  %s ' "$1" > /dev/tty; IFS= read -r a < /dev/tty; printf '%s' "$a"; }
yesno() { # yesno "question" [default y|n]
    local d="${2:-y}" a hint="Y/n"; [ "$d" = n ] && hint="y/N"
    a=$(ask "$1 [$hint]")
    [ -z "$a" ] && a="$d"
    case "$a" in [yYjJ]*) return 0 ;; *) return 1 ;; esac
}
# A menu like the Windows installer's: arrow keys and Enter, and the first option is picked unless you move.
# select_one "question" "option" "option" ...; the number of the choice (0, 1, ...) ends up in $CHOSEN.
select_one() {
    local q="$1" sel=0 n i key rest; shift
    n=$#
    printf '\033[?25l' > /dev/tty
    while :; do
        {
            printf '  %s%s%s\n' "$(c 1)" "$q" "$(c 0)"
            i=0; for opt in "$@"; do
                if [ "$i" -eq "$sel" ]; then printf '   %s> %s%s\n' "$(c '38;5;191')" "$opt" "$(c 0)"; else printf '     %s%s%s\n' "$(c 2)" "$opt" "$(c 0)"; fi
                i=$((i + 1))
            done
            printf '  %suse the arrow keys and Enter%s\n' "$(c 2)" "$(c 0)"
        } > /dev/tty
        key=""; IFS= read -rsn1 key < /dev/tty
        if [ "$key" = $'\033' ]; then rest=""; IFS= read -rsn2 -t 1 rest < /dev/tty; key="$key$rest"; fi
        case "$key" in
            "") break ;;
            $'\033[A'|$'\033[D'|$'\033OA'|$'\033OD') sel=$(( (sel + n - 1) % n )) ;;
            $'\033[B'|$'\033[C'|$'\033OB'|$'\033OC'|$'\t') sel=$(( (sel + 1) % n )) ;;
            [1-9]) if [ "$key" -le "$n" ]; then sel=$((key - 1)); break; fi ;;
        esac
        printf '\033[%dA\033[J' $((n + 2)) > /dev/tty
    done
    printf '\033[%dA\033[J' $((n + 2)) > /dev/tty
    i=0; for opt in "$@"; do [ "$i" -eq "$sel" ] && printf '  %s[ok]%s %s %s%s%s\n' "$(c 32)" "$(c 0)" "$q" "$(c 2)" "$opt" "$(c 0)" > /dev/tty; i=$((i + 1)); done
    printf '\033[?25h' > /dev/tty
    CHOSEN=$sel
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
    tv_info
    ok "Connected to $TV_NAME (Android $(sh_tv 'getprop ro.build.version.release'))"
    [ "$SDK" -ge 28 ] 2>/dev/null || fail "Veil needs Android 9 or newer."
}

tv_id() { sh_tv "settings get secure android_id"; }

# ---- Install reports (only sent when the person says yes) ----

# Only letters, digits and a few signs, at most 48 characters: the report server refuses anything else.
clean_prop() {
    local t; t=$(printf '%s' "$1" | tr -cd 'A-Za-z0-9 ._()+/-' | sed 's/^ *//; s/ *$//' | cut -c1-48 | sed 's/ *$//')
    [ -n "$t" ] && printf '%s' "$t" || printf unknown
}
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# TV names: the same rules as prettyName in reports/worker.js and Pretty-Name in install.ps1.
pretty_name() { # brand manufacturer model device
    local b="" x lb
    case "$(lower "$4")" in
        kirkwood) echo "Google TV Streamer 4K"; return ;; sabrina) echo "Chromecast with Google TV (4K)"; return ;;
        boreal) echo "Chromecast with Google TV (HD)"; return ;; mdarcy) echo "NVIDIA SHIELD TV Pro"; return ;;
        sif|darcy|foster) echo "NVIDIA SHIELD TV"; return ;;
    esac
    for x in "$1" "$2"; do
        case "$(lower "$x")" in ""|android|alps|generic|unknown|rockchip|amlogic|mediatek|mtk|realtek|allwinner|atv|full) ;; *) b="$x"; break ;; esac
    done
    [ -z "$b" ] && { echo "$3"; return; }
    lb=$(lower "$b")
    case "$lb" in
        tcl) b=TCL ;; lg|lge) b=LG ;; nvidia) b=NVIDIA ;; tpv|philips) b=Philips ;; hisense) b=Hisense ;; onn|walmart) b=onn. ;;
        xiaomi) b=Xiaomi ;; sony) b=Sony ;; sharp) b=Sharp ;; google) b=Google ;; jvc) b=JVC ;; rca) b=RCA ;; jbl) b=JBL ;;
        mecool) b=MECOOL ;; iffalcon) b=iFFALCON ;; skyworth) b=Skyworth ;; toshiba) b=Toshiba ;; panasonic) b=Panasonic ;;
        thomson) b=Thomson ;; nokia) b=Nokia ;; motorola) b=Motorola ;; homatics) b=Homatics ;; ugoos) b=Ugoos ;;
        formuler) b=Formuler ;; dune) b="Dune HD" ;; vu) b=Vu ;; realme) b=realme ;; bouygues) b=Bouygues ;;
        *) if printf '%s' "$b" | grep -qE '^[a-z]+$|^[A-Z]{4,}$'; then b="$(printf '%s' "${b:0:1}" | tr '[:lower:]' '[:upper:]')$(lower "${b:1}")"; fi ;;
    esac
    lb=$(lower "${b%.}")
    case "$(lower "$3")" in "$lb"*) echo "$3" ;; *) echo "$b $3" ;; esac
}

tv_info() {
    BRAND=$(clean_prop "$(sh_tv 'getprop ro.product.brand')"); MANUF=$(clean_prop "$(sh_tv 'getprop ro.product.manufacturer')")
    MODEL_C=$(clean_prop "$(sh_tv 'getprop ro.product.model')"); DEVICE=$(clean_prop "$(sh_tv 'getprop ro.product.device')")
    ANDROID=$(sh_tv 'getprop ro.build.version.release' | grep -oE '^[0-9]{1,2}(\.[0-9]{1,2}){0,2}' | head -1); [ -n "$ANDROID" ] || ANDROID=0
    TV_KEY=$(lower "$BRAND|$MODEL_C|$DEVICE")
    TV_NAME=$(pretty_name "$BRAND" "$MANUF" "$MODEL_C" "$DEVICE")
}

# A random number for this TV, made up here and kept on this computer (not taken from the TV).
report_id() {
    local f id; f="$DIR/tv-report-$(tv_id).txt"
    id=$(cat "$f" 2>/dev/null | tr -d '[:space:]')
    if ! printf '%s' "$id" | grep -qE '^[a-f0-9]{32}$'; then
        id=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n'); mkdir -p "$DIR"; printf '%s' "$id" > "$f"
    fi
    printf '%s' "$id"
}

# "Works on your TV" (when 3 or more TVs like it installed and started Veil), then the question.
ask_report() {
    local line count name
    line=$(curl -fsS -m 5 "$TV_LIST" 2>/dev/null | awk -F '\t' -v k="$TV_KEY" '$1 == k { print; exit }')
    echo
    if [ -n "$line" ]; then
        name=$(printf '%s' "$line" | cut -f2); count=$(printf '%s' "$line" | cut -f3)
        printf '  %s[ok]%s %sWorks on your %s%s\n' "$(c 32)" "$(c 0)" "$(c 1)" "$name" "$(c 0)"
        say "Veil is installed and running on $count TVs like yours."
        echo
    fi
    printf '  %sHelp others with the same TV?%s\n' "$(c 1)" "$(c 0)"
    say "When it's finished, the installer can send one anonymous report. Only this:"
    say "  $TV_NAME - Android $ANDROID - the Veil version - $OS_NAME - whether it worked"
    say "  (or the step where it stopped), and a random number so your TV is counted only once."
    say "Never sent: your name, accounts, Wi-Fi, apps or what you watch. IP addresses aren't stored."
    say "Details: trbrnt.github.io/Veil/#install-reports"
    echo
    select_one "Send an anonymous install report?" "Yes, send the report" "No, don't send anything"
    [ "$CHOSEN" = 0 ] && REPORT=yes && REPORT_ID=$(report_id)
    return 0
}

send_report() { # result error started home_direct
    [ "$REPORT" = yes ] || return 1
    REPORT=""   # once per run
    local stage="$STAGE" sdk="${SDK:-0}"; [ "$1" = ok ] && stage=done
    case "$sdk" in ''|*[!0-9]*) sdk=0 ;; esac
    curl -fsS -m 6 -o /dev/null -X POST -H "Content-Type: application/json" -A "Veil-installer" --data-binary @- "$REPORTS/v1/report" 2>/dev/null <<EOF
{"v":1,"tv":"$REPORT_ID","brand":"$BRAND","manufacturer":"$MANUF","model":"$MODEL_C","device":"$DEVICE","android":"$ANDROID","sdk":$sdk,"veil":"$VER_SENT","os":"$OS_ID","kind":"$KIND","result":"$1","stage":"$stage","error":"$2","started":$3,"home_direct":$4}
EOF
}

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
    local api json url sha name ver apk out settings="" home_direct=true started=false i
    STAGE=download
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

    [ -z "${VEIL_APK:-}" ] && printf '%s' "$ver" | grep -qE '^v?[0-9]{1,2}\.[0-9]{1,3}\.[0-9]{1,3}$' && VER_SENT="$ver"
    STAGE=backup
    backup_tv
    if sh_tv "pm list packages $PKG" | grep -qx "package:$PKG"; then KIND=update; say "Veil is already on this TV."; else KIND=install; fi
    STAGE=install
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
    STAGE=setup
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
    if ! sh_tv "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME" | grep -q "$PKG"; then
        home_direct=false
        warn "This TV still opens its own home screen first. Veil takes over when you press Home (a short flash is normal)."
    fi
    # Open Veil on its phone setup screen (every install from here; Veil's own updates don't).
    sh_tv "am broadcast -f 0x20 -n $PKG/.SettingsTransfer -a $PKG.OPEN_SETUP" >/dev/null
    sh_tv "am start -a android.intent.action.MAIN -c android.intent.category.HOME" >/dev/null

    step "Done!"
    say "Veil is open on the TV. Scan the code on the screen with your phone to finish setting it up."
    say "Veil updates itself from now on. To remove it later, run this installer again and choose 'Remove Veil'."
    say "You can turn off Wireless/USB debugging on the TV now if you like; Veil doesn't need it."
    if [ "$REPORT" = yes ]; then
        # Started = Veil is running on the TV after opening Home.
        for i in 1 2 3 4 5; do [ -n "$(sh_tv "pidof $PKG")" ] && { started=true; break; }; sleep 1; done
        send_report ok "" "$started" "$home_direct" && { echo; say "$(c 2)Thanks: the anonymous install report was sent.$(c 0)"; }
    fi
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
case "$(uname -s)" in Darwin) OS_ID=macos; OS_NAME=macOS ;; *) OS_ID=linux; OS_NAME=Linux ;; esac
select_one "What would you like to do?" "Install or update Veil" "Remove Veil and restore the TV"
CHOICE=$((CHOSEN + 1))
get_adb
connect_tv
if [ "$CHOICE" = 1 ]; then ask_report; install_veil; else remove_veil; fi
"$ADB" kill-server >/dev/null 2>&1
echo
