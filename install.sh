#!/usr/bin/env bash
# Veil installer for macOS and Linux. Open source: https://github.com/trbrnt/Veil
#
# Run it in a terminal:
#     curl -fsSL https://trbrnt.github.io/Veil/install.sh | bash
#
# It connects to your TV over Wi-Fi (Android's wireless or network debugging), installs the latest official
# Veil release from GitHub, and sets it up. It asks before every change on the TV, saves the TV's own
# settings first so everything can be undone, and offers "Remove Veil" in the same menu. An older Veil that
# was built on another computer is replaced (its settings are kept; sign-ins are reconnected on the phone).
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
#
# It looks and works like the Windows installer (install.ps1), and runs on the bash that comes with macOS
# (3.2) without anything else installed: the QR code and the phone setup checklist are done in bash and awk.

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
case "$(uname -s)" in Darwin) OS_ID=macos; OS_NAME=macOS ;; *) OS_ID=linux; OS_NAME=Linux ;; esac

# ==== Look ===========================================================================================

E=$'\033'; R="${E}[0m"; B="${E}[1m"
# 24-bit colour where the terminal has it, else the nearest of the 256 colours (macOS Terminal).
TRUECOLOR=0
case "${COLORTERM:-}" in *truecolor*|*24bit*) TRUECOLOR=1 ;; esac
case "${TERM_PROGRAM:-}" in iTerm.app|WezTerm|vscode|ghostty|Hyper|WarpTerminal|Tabby) TRUECOLOR=1 ;; esac
c256() { # r g b -> C256
    local mx=$1 mn=$1 g
    (($2 > mx)) && mx=$2; (($3 > mx)) && mx=$3; (($2 < mn)) && mn=$2; (($3 < mn)) && mn=$3
    if ((mx - mn < 14)); then
        g=$(( (($1 + $2 + $3) / 3 - 3) / 10 )); ((g < 0)) && g=0; ((g > 23)) && g=23
        C256=$((232 + g))
    else
        C256=$(( 16 + 36 * (($1 * 5 + 127) / 255) + 6 * (($2 * 5 + 127) / 255) + ($3 * 5 + 127) / 255 ))
    fi
}
fg() { if ((TRUECOLOR)); then FG="${E}[38;2;$1;$2;$3m"; else c256 "$1" "$2" "$3"; FG="${E}[38;5;${C256}m"; fi; }
bgc() { if ((TRUECOLOR)); then BG="${E}[48;2;$1;$2;$3m"; else c256 "$1" "$2" "$3"; BG="${E}[48;5;${C256}m"; fi; }
# MR MG MB = colour "a" moved towards colour "b" by t (0..1000).
mix() {
    local t=$7; ((t < 0)) && t=0; ((t > 1000)) && t=1000
    MR=$(( $1 + ($4 - $1) * t / 1000 )); MG=$(( $2 + ($5 - $2) * t / 1000 )); MB=$(( $3 + ($6 - $3) * t / 1000 ))
}
LIME="217 255 107"; TEAL="94 240 194"; WHITE="255 255 255"; SILVER="150 156 170"; DARK="40 46 56"
fg 217 255 107; ACC=$FG
fg 244 245 247; TXT=$FG
fg 128 135 150; DIM=$FG
fg 72 78 92; FAINT=$FG
fg 255 128 116; RED=$FG
fg 255 200 96; AMBER=$FG
fg 123 228 149; GREEN=$FG
fg 255 255 255; BRIGHT=$FG
# Text with a colour gradient across it: grad "text" "r g b" "r g b" -> GRAD
grad() {
    local text="$1" n=${#1} i out="" d
    d=$((n > 1 ? n - 1 : 1))
    for ((i = 0; i < n; i++)); do mix $2 $3 $((i * 1000 / d)); fg $MR $MG $MB; out+="$FG${text:i:1}"; done
    GRAD="$out$R"
}
rep() { local s="" i; for ((i = 0; i < $2; i++)); do s+="$1"; done; REP="$s"; }

UTF=0
case "${LC_ALL:-}${LC_CTYPE:-}${LANG:-}" in *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) UTF=1 ;; esac
[ "$OS_ID" = macos ] && UTF=1
if ((UTF)); then
    G_TOP='┌'; G_BAR='│'; G_END='└'; G_LINE='─'; G_HEAVY='━'; G_ACTIVE='◆'; G_DONE='◇'; G_ON='●'; G_OFF='○'
    G_WARN='▲'; G_FAIL='■'; G_ARROW='›'; G_DOT='·'; G_TL='╭'; G_TR='╮'; G_BL='╰'; G_BR='╯'; G_V='│'
    G_TEE='├'; G_DOWN='┬'; G_DBL='═'; G_X='×'; G_BLOCK='█'; G_HALF='▀'; G_CUR='▌'; G_BULLET='•'; G_DEG='°'
else
    G_TOP='+'; G_BAR='|'; G_END='+'; G_LINE='-'; G_HEAVY='='; G_ACTIVE='*'; G_DONE='o'; G_ON='*'; G_OFF='o'
    G_WARN='!'; G_FAIL='x'; G_ARROW='>'; G_DOT='-'; G_TL='+'; G_TR='+'; G_BL='+'; G_BR='+'; G_V='|'
    G_TEE='+'; G_DOWN='+'; G_DBL='='; G_X='x'; G_BLOCK='#'; G_HALF=''; G_CUR='_'; G_BULLET='o'; G_DEG='o'
fi

W() { printf '%s' "$1"; }
WL() { printf '%s\n' "${1:-}"; }
up() { (($1 > 0)) && printf '%s' "${E}[$1A"$'\r'"${E}[0J"; }
hide_cursor() { W "${E}[?25l"; }
show_cursor() { W "${E}[?25h"; }

rail() { WL "  $FAINT$G_BAR$R"; }
info() { WL "  $FAINT$G_BAR$R  $DIM$1$R"; }
good() { W "  $BRIGHT$G_ACTIVE$R  $B$BRIGHT$1$R"; sleep 0.055; WL $'\r'"${E}[2K  $GREEN$G_DONE$R  $TXT$1$R"; }
warn() { WL "  $AMBER$G_WARN$R  $AMBER$1$R"; }
fail() {
    FAIL_TEXT="$1"
    spin_clear; cooked; show_cursor
    WL "  $FAINT$G_BAR$R"; WL "  $RED$G_FAIL$R  $RED$1$R"; WL "  $FAINT$G_END$R"
    if [ "$REPORT" = yes ]; then
        local code res=failed
        case "$1" in
            *INSTALL_FAILED_*) code=$(printf '%s' "$1" | grep -oE 'INSTALL_FAILED_[A-Z_]+' | head -1) ;;
            Stopped*) code=said-no; res=stopped ;;
            *checksum*) code=checksum ;;
            *"no Veil release"*|*"no APK"*) code=no-release ;;
            "Installing failed"*) code=install-failed ;;
            *) code=failed ;;
        esac
        send_report "$res" "$code" false false && { WL "  ${DIM}An anonymous report about this was sent, so it can be looked into.$R"; WL; }
    fi
    exit 1
}

# ---- The keyboard ----
# Keys are read straight from the terminal: no echo, no Enter needed, and a wait of at most 0.1 s, so the
# screen can keep moving while nothing is pressed.
STTY0=$(stty -g 2>/dev/null < /dev/tty)
raw() { stty -echo -icanon -icrnl min 0 time 1 2>/dev/null < /dev/tty; }
cooked() { [ -n "$STTY0" ] && stty "$STTY0" 2>/dev/null < /dev/tty; }
# KEY = enter, up, down, left, right, tab, backspace or the character; false when nothing was pressed.
poll_key() {
    local k
    k=$(dd bs=8 count=1 2>/dev/null < /dev/tty)
    [ -z "$k" ] && return 1
    case "$k" in
        $'\r'*) KEY=enter ;;
        $'\033[A'*|$'\033OA'*) KEY=up ;;
        $'\033[B'*|$'\033OB'*) KEY=down ;;
        $'\033[C'*|$'\033OC'*) KEY=right ;;
        $'\033[D'*|$'\033OD'*) KEY=left ;;
        $'\t'*) KEY=tab ;;
        $'\177'*|$'\b'*) KEY=backspace ;;
        $'\033'*) KEY=escape ;;
        *) KEY=${k:0:1} ;;
    esac
    return 0
}

ROWS=24; COLS=80
SZ=$(stty size 2>/dev/null < /dev/tty); case "$SZ" in *[0-9]" "[0-9]*) ROWS=${SZ% *}; COLS=${SZ#* } ;; esac

# ---- The logo ----
# "VEIL" in block letters (# = full block, the rest are box-drawing pieces), plus Veil's lime full stop.
LOGO_ROWS=(
    "##7   ##7#######7##7##7         "
    "##|   ##|##F====J##|##|         "
    "##|   ##|#####7  ##|##|         "
    "L##7 ##FJ##F==J  ##|##|         "
    " L####FJ #######7##|#######7 ##7"
    "  L===J  L======JL=JL======J L=J"
)
LOGO_SHADES=("250 251 253" "232 235 241" "210 215 225" "186 192 205" "160 167 182" "120 127 143")
LOGO_W=32
LG=(); LB=()
for ((i = 0; i < 6; i++)); do
    for ((j = 0; j < LOGO_W; j++)); do
        case "${LOGO_ROWS[i]:j:1}" in
            '#') g='█' ;; 7) g='╗' ;; '|') g='║' ;; F) g='╔' ;; '=') g='═' ;; J) g='╝' ;; L) g='╚' ;; *) g='' ;;
        esac
        LG[i * LOGO_W + j]=$g
        if ((j >= 29)); then fg $LIME; else fg ${LOGO_SHADES[i]}; fi
        LB[i * LOGO_W + j]=$FG
    done
done
# Sine table (x1000) for 0, 0.1, ... 6.2 radians, for the snow and the confetti.
SIN=($(awk 'BEGIN { for (i = 0; i < 63; i++) printf "%d ", sin(i / 10) * 1000 }'))

# One frame of the logo; hi is where the diagonal light sweep is, in tenths (far away = no sweep).
logo_frame() {
    local hi=$1 i j k d out="" g base hl
    for ((i = 0; i < 6; i++)); do
        out+="    "
        for ((j = 0; j < LOGO_W; j++)); do
            k=$((i * LOGO_W + j)); g=${LG[k]}
            if [ -z "$g" ]; then out+=" "; continue; fi
            d=$((j * 10 + i * 16 - hi)); ((d < 0)) && d=$((-d))
            if ((d < 50)); then
                if ((j >= 29)); then base=$LIME; hl=$WHITE; else base=${LOGO_SHADES[i]}; hl="236 255 190"; fi
                mix $base $hl $((1000 - d * 20)); fg $MR $MG $MB; out+="$FG$g"
            else
                out+="${LB[k]}$g"
            fi
        done
        out+="$R"$'\n'
    done
    W "$out"
}

logo() {
    hide_cursor
    WL
    if ((!UTF)); then WL "    $B${TXT}veil$ACC.$R"; WL; WL "    ${TXT}A calmer, private home screen for Android TV$R"; WL; show_cursor; return; fi
    local f i j k at out g base hi n tag="A calmer, private home screen for Android TV"
    local -a settle noise
    noise=('░' '▒' '▓')
    # Each block settles at its own moment, roughly left to right; before that it flickers as static.
    for ((k = 0; k < 6 * LOGO_W; k++)); do settle[k]=$(( (k % LOGO_W) * 6 / 10 + RANDOM % 10 )); done
    for ((f = 0; f <= 30; f++)); do
        out=""
        for ((i = 0; i < 6; i++)); do
            out+="    "
            for ((j = 0; j < LOGO_W; j++)); do
                k=$((i * LOGO_W + j)); g=${LG[k]}; at=${settle[k]}
                if [ -z "$g" ] || ((f < at - 7)); then out+=" "
                elif ((f >= at)); then
                    # Just landed: a white flash that fades into the letter's colour.
                    if ((j >= 29)); then base=$LIME; else base=${LOGO_SHADES[i]}; fi
                    mix $WHITE $base $(( (f - at) * 333 )); fg $MR $MG $MB; out+="$FG$g"
                else
                    mix $TEAL $LIME $((RANDOM % 1000)); fg $MR $MG $MB; out+="$FG${noise[RANDOM % 3]}"
                fi
            done
            out+="$R"$'\n'
        done
        W "$out${E}[6A"; sleep 0.016
    done
    for ((hi = -80; hi <= 460; hi += 25)); do logo_frame $hi; W "${E}[6A"; sleep 0.014; done
    logo_frame -1000
    WL
    # The tagline types itself out, with a blinking cursor at the end.
    W "    $TXT"
    for ((k = 0; k < ${#tag}; k += 2)); do W "${tag:k:2}"; W "$ACC$G_CUR$TXT"$'\b'; sleep 0.012; done
    for ((k = 0; k < 3; k++)); do W " "$'\b'; sleep 0.11; W "$ACC$G_CUR$R"$'\b'; sleep 0.11; done
    W " "; WL "$R"
    WL "    ${DIM}installer $G_DOT open source $G_DOT github.com/trbrnt/Veil$R"
    WL
    # A lime-to-teal rule that draws itself.
    W "    "; n=44
    for ((k = 0; k < n; k++)); do mix $LIME $TEAL $((k * 1000 / (n - 1))); fg $MR $MG $MB; W "$FG$G_HEAVY"; ((k % 4 == 3)) && sleep 0.008; done
    WL "$R"; WL
    show_cursor
}

# While the first menu waits, a light sweeps across the logo every few seconds. It's drawn in place at the
# top of the screen (the screen was cleared at the start and is tall enough, so nothing has scrolled).
IDLE=0; TICK=0
LOGO_LIVE=0; ((UTF && ROWS >= 22)) && LOGO_LIVE=1
living_logo() {
    ((LOGO_LIVE)) || return
    TICK=$((TICK + 1))
    local t=$((TICK % 45))
    ((t > 12)) && return
    W "${E}7${E}[2;1H"
    if ((t == 12)); then logo_frame -1000; else logo_frame $((t * 46 - 80)); fi
    W "${E}8"
}

# December snow (Dec 1 - Jan 6, like Veil's own): a few flakes drift past the logo while the first menu waits,
# only through the gaps between the letters.
SNOWY=0
MON=$(date +%m); DAY=$(date +%d)
if ((10#$MON == 12)) || { ((10#$MON == 1)) && ((10#$DAY <= 6)); }; then SNOWY=1; fi
((LOGO_LIVE)) || SNOWY=0
FA=(); FX=(); FY=(); FV=(); FP=(); FGL=(); FC=(); FOX=(); FOY=()
snow_free() { # x y
    local x=$1 y=$2 w=$((COLS - 1 < 76 ? COLS - 1 : 76))
    if ((x < 0 || x >= w || y < 0 || y > 7)); then return 1; fi
    if ((y >= 1 && y <= 6 && x >= 4 && x < 4 + LOGO_W)); then [ -z "${LG[(y - 1) * LOGO_W + x - 4]}" ]; return; fi
    return 0
}
snow_tick() {
    ((SNOWY)) || return
    local out="${E}7" w=$((COLS - 2 < 76 ? COLS - 2 : 76)) i n=0 depth xi yi a gl
    for ((i = 0; i < 18; i++)); do ((${FA[i]:-0})) && n=$((n + 1)); done
    if ((n < 18 && RANDOM % 100 < 22)); then
        for ((i = 0; i < 18; i++)); do
            if ((!${FA[i]:-0})); then
                depth=$((RANDOM % 1000))
                FA[i]=1; FX[i]=$(( (RANDOM % w) * 100 )); FY[i]=0; FV[i]=$((8 + depth * 17 / 1000)); FP[i]=$((RANDOM % 63))
                case $((RANDOM % 3)) in 0) gl='*' ;; 1) gl=$G_DOT ;; *) gl=$G_BULLET ;; esac
                FGL[i]=$gl; mix 90 100 120 225 235 250 $depth; fg $MR $MG $MB; FC[i]=$FG; FOX[i]=-1; FOY[i]=-1
                break
            fi
        done
    fi
    for ((i = 0; i < 18; i++)); do
        ((${FA[i]:-0})) || continue
        if ((FOX[i] >= 0)) && snow_free ${FOX[i]} ${FOY[i]}; then out+="${E}[$((FOY[i] + 1));$((FOX[i] + 1))H "; fi
        FY[i]=$((FY[i] + FV[i]))
        a=$(( (FP[i] + FY[i] * 13 / 100) % 63 ))
        FX[i]=$((FX[i] + SIN[a] * 33 / 1000))
        xi=$((FX[i] / 100)); yi=$((FY[i] / 100)); ((FX[i] < 0)) && xi=-1
        if ((yi > 7)); then FA[i]=0; continue; fi
        if snow_free $xi $yi; then out+="${E}[$((yi + 1));$((xi + 1))H${FC[i]}${FGL[i]}$R"; FOX[i]=$xi; FOY[i]=$yi; else FOX[i]=-1; fi
    done
    W "$out${E}8"
}
snow_clear() {
    local out="${E}7" i
    for ((i = 0; i < 18; i++)); do
        if ((${FA[i]:-0} && ${FOX[i]:--1} >= 0)) && snow_free ${FOX[i]} ${FOY[i]}; then out+="${E}[$((FOY[i] + 1));$((FOX[i] + 1))H "; fi
        FA[i]=0
    done
    W "$out${E}8"
}

# After the first menu the logo wipes away and a slim header stays pinned at the top: the wordmark and the
# steps (done, now, next). Everything below scrolls under it (a terminal scroll region).
PINNED=0; STEP_NAMES=(); STEP_AT=0; STEPS=4
draw_header() {
    ((PINNED)) || return
    local i n=${#STEP_NAMES[@]} nm line rule rw k t
    grad "veil" "$WHITE" "200 206 218"
    line="  $B$GRAD$ACC.$R      "
    for ((i = 0; i < n; i++)); do
        nm=${STEP_NAMES[i]}
        if ((i < STEP_AT - 1)); then line+="$GREEN$G_ON $TXT$nm$R"
        elif ((i == STEP_AT - 1)); then line+="$ACC$G_ACTIVE $B$TXT$nm$R"
        else line+="$FAINT$G_OFF $DIM$nm$R"; fi
        if ((i < n - 1)); then
            if ((i < STEP_AT - 1)); then rep "$G_HEAVY" 3; line+="  $GREEN$REP$R  "; else rep "$G_LINE" 3; line+="  $FAINT$REP$R  "; fi
        fi
    done
    rw=$((COLS - 4 < 84 ? COLS - 4 : 84)); rule="  "
    for ((k = 0; k < rw; k++)); do
        mix $LIME $TEAL $((k * 1000 / rw)); t=$((k * k * 1000 / (rw * rw)))
        mix $MR $MG $MB 26 30 38 $t; fg $MR $MG $MB; rule+="$FG$G_LINE"
    done
    W "${E}7${E}[1;1H${E}[2K$line${E}[2;1H${E}[2K$rule$R${E}8"
}
pin_header() {
    local ln
    hide_cursor
    # Wipe the intro away, bottom to top.
    for ((ln = 22; ln >= 1; ln--)); do W "${E}[${ln};1H${E}[2K"; ((ln % 2 == 0)) && sleep 0.009; done
    W "${E}[2J${E}[3J${E}[H"
    show_cursor
    ((ROWS < 20)) && return   # too small a window for a pinned header: just scroll normally
    STEP_NAMES=("$@"); PINNED=1
    W "${E}[4;${ROWS}r${E}[4;1H"
    draw_header
}
unpin() { ((PINNED)) && { W "${E}7${E}[r${E}8"; PINNED=0; }; }

# Section headers: the step number in a solid lime chip, then the title.
section() {
    local n=$1 title="$2" chip
    STEP_AT=$n; draw_header
    bgc 217 255 107; fg 16 18 22
    chip="$BG$FG$B $n $R"
    rep "$G_LINE" $((46 - ${#title} > 3 ? 46 - ${#title} : 3))
    grad "$title" "$WHITE" "185 191 205"
    WL "  $FAINT$G_BAR$R"
    WL "  $FAINT$G_TEE$G_LINE$R $chip  $B$GRAD  $FAINT$REP $DIM$n/$STEPS$R"
    WL "  $FAINT$G_BAR$R"
}

# ---- Questions ----

# select_one "question" "option" "option" ...: arrow keys and Enter (or the option's number); the first
# option is picked unless you move. The number of the choice (0, 1, ...) ends up in CHOSEN.
sel_draw() {
    local i out="  $ACC$G_ACTIVE$R  $B$TXT$S_Q$R"$'\n'
    for ((i = 0; i < ${#S_O[@]}; i++)); do
        if ((i == S_SEL)); then out+="  $ACC$G_BAR$R  $ACC$G_ON$R $TXT${S_O[i]}$R"$'\n'
        else out+="  $ACC$G_BAR$R  $FAINT$G_OFF $DIM${S_O[i]}$R"$'\n'; fi
    done
    W "$out  $ACC$G_END$R  ${FAINT}use the arrow keys and Enter$R"$'\n'
}
select_one() {
    S_Q="$1"; shift; S_O=("$@"); S_SEL=0
    local n=$#
    hide_cursor; raw
    sel_draw
    while :; do
        until poll_key; do ((IDLE)) && { living_logo; snow_tick; }; done
        case "$KEY" in
            enter) break ;;
            up|left) S_SEL=$(( (S_SEL + n - 1) % n )) ;;
            down|right|tab) S_SEL=$(( (S_SEL + 1) % n )) ;;
            [1-9]) if ((KEY <= n)); then S_SEL=$((KEY - 1)); break; fi; continue ;;
            *) continue ;;
        esac
        up $((n + 2)); sel_draw
    done
    up $((n + 2))
    WL "  $GREEN$G_DONE$R  $TXT$S_Q$R"
    WL "  $FAINT$G_BAR$R  $DIM${S_O[S_SEL]}$R"
    cooked; show_cursor
    CHOSEN=$S_SEL
}

# confirm "question" [yes|no]: Yes / No side by side; true for Yes.
confirm() {
    local q="$1" yes=1 y n
    [ "${2:-yes}" = no ] && yes=0
    hide_cursor; raw
    while :; do
        if ((yes)); then y="$ACC$G_ON$R ${TXT}Yes$R"; n="$FAINT$G_OFF ${DIM}No$R"; else y="$FAINT$G_OFF ${DIM}Yes$R"; n="$ACC$G_ON$R ${TXT}No$R"; fi
        W "  $ACC$G_ACTIVE$R  $B$TXT$q$R"$'\n'"  $ACC$G_BAR$R  $y  $FAINT/$R  $n"$'\n'"  $ACC$G_END$R"$'\n'
        until poll_key; do :; done
        case "$KEY" in
            enter) break ;;
            y|Y) yes=1; break ;;
            n|N) yes=0; break ;;
            up|down|left|right|tab) yes=$((1 - yes)) ;;
        esac
        up 3
    done
    up 3
    WL "  $GREEN$G_DONE$R  $TXT$q$R"
    if ((yes)); then WL "  $FAINT$G_BAR$R  ${DIM}Yes$R"; else WL "  $FAINT$G_BAR$R  ${DIM}No$R"; fi
    cooked; show_cursor
    ((yes))
}

# ask "question" ["hint"]: a line of text, in ANSWER.
ask() {
    local q="$1" hint="${2:-}" a
    WL "  $ACC$G_ACTIVE$R  $B$TXT$q$R"
    [ -n "$hint" ] && WL "  $ACC$G_BAR$R  $FAINT$hint$R"
    W "  $ACC$G_BAR$R  $ACC$G_ARROW$R $TXT"
    IFS= read -r a < /dev/tty
    W "$R"
    if [ -n "$hint" ]; then up 3; else up 2; fi
    a=$(printf '%s' "$a" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    WL "  $GREEN$G_DONE$R  $TXT$q$R"
    WL "  $FAINT$G_BAR$R  $DIM${a:-(empty)}$R"
    ANSWER=$a
}

# Six boxes that fill in as the code is typed; it continues by itself after the last digit. CODE = the digits.
code_draw() {
    local k c inner top="" mid="" bot="" len=6 dn=${#CODE}
    fg $TEAL; local teal=$FG
    for ((k = 0; k < len; k++)); do
        if ((k == dn)); then c=$ACC; elif ((k < dn)); then c=$teal; else c=$FAINT; fi
        if ((k < dn)); then inner="$B$BRIGHT${CODE:k:1}$R"; elif ((k == dn)); then inner="${ACC}_$R"; else inner=" "; fi
        top+="$c$G_TL$G_LINE$G_LINE$G_LINE$G_TR$R "
        mid+="$c$G_V$R $inner $c$G_V$R "
        bot+="$c$G_BL$G_LINE$G_LINE$G_LINE$G_BR$R "
        if ((k == 2)); then top+="  "; mid+="  "; bot+="  "; fi
    done
    W "  $ACC$G_ACTIVE$R  $B$TXT$CODE_Q$R"$'\n'"  $ACC$G_BAR$R  $top"$'\n'"  $ACC$G_BAR$R  $mid"$'\n'"  $ACC$G_BAR$R  $bot"$'\n'"  $ACC$G_END$R  ${FAINT}type the code shown on the TV$R"$'\n'
}
ask_code() {
    CODE_Q="$1"; CODE=""
    hide_cursor; raw
    code_draw
    while ((${#CODE} < 6)); do
        until poll_key; do :; done
        case "$KEY" in
            [0-9]) CODE+=$KEY ;;
            backspace) [ -n "$CODE" ] && CODE=${CODE%?} ;;
            *) continue ;;
        esac
        up 5; code_draw
    done
    sleep 0.26
    up 5
    WL "  $GREEN$G_DONE$R  $TXT$CODE_Q$R"
    WL "  $FAINT$G_BAR$R  $DIM${CODE:0:3} ${CODE:3}$R"
    cooked; show_cursor
}

pause_until() {
    WL "  $ACC$G_ACTIVE$R  $B$TXT$1$R"
    WL "  $ACC$G_END$R  ${FAINT}press Enter when the TV shows the code$R"
    hide_cursor; raw
    while :; do poll_key && [ "$KEY" = enter ] && break; done
    cooked; show_cursor
    up 2
    WL "  $GREEN$G_DONE$R  $TXT$1$R"
}

# ---- Waiting ----

FRAME=0
# A comet streaking along a short track. -> SPIN
spin_dots() {
    local n=10 head=$(( FRAME % 16 - 1 )) q d s=""
    for ((q = 0; q < n; q++)); do
        d=$((head - q))
        if ((d == 0)); then s+="$BRIGHT$G_HEAVY"
        elif ((d > 0 && d < 6)); then mix $LIME $DARK $((d * 1000 / 6)); fg $MR $MG $MB; s+="$FG$G_HEAVY"
        else s+="$FAINT$G_LINE"; fi
    done
    SPIN="$s$R"
}
# The label with a light sweeping through it. -> SHIM
shimmer() {
    local text="$1" n=${#1} pos k d t out=""
    pos=$(( FRAME % (n + 14) - 5 ))
    for ((k = 0; k < n; k++)); do
        d=$((k - pos)); ((d < 0)) && d=$((-d))
        if ((d < 5)); then t=$((1000 - d * 200)); else t=0; fi
        mix $SILVER $WHITE $t; fg $MR $MG $MB; out+="$FG${text:k:1}"
    done
    SHIM="$out$R"
}
spin_frame() { FRAME=$((FRAME + 1)); spin_dots; shimmer "$1"; W $'\r'"${E}[2K  $SPIN $SHIM"; }
spin_clear() { W $'\r'"${E}[2K"; }

# run_adb "label" timeout args...: runs adb with a spinner (no spinner without a label); everything it printed
# ends up in OUT. With a timeout (seconds) it gives up and OUT is "TIMEOUT" (adb can wait forever, for
# example on a wrong pairing code).
run_adb() {
    local label="$1" to="$2" tmp pid t0=$SECONDS; shift 2
    tmp=$(mktemp "${TMPDIR:-/tmp}/veil.XXXXXX")
    "$ADB" "$@" < /dev/null > "$tmp" 2>&1 &
    pid=$!
    [ -n "$label" ] && hide_cursor
    while kill -0 "$pid" 2>/dev/null; do
        if ((to > 0 && SECONDS - t0 >= to)); then
            kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
            rm -f "$tmp"; OUT="TIMEOUT"
            [ -n "$label" ] && { spin_clear; show_cursor; }
            return 1
        fi
        [ -n "$label" ] && spin_frame "$label"
        sleep 0.12
    done
    wait "$pid" 2>/dev/null
    OUT=$(tr -d '\r' < "$tmp"); rm -f "$tmp"
    [ -n "$label" ] && { spin_clear; show_cursor; }
    return 0
}
# (stdin from /dev/null: with "curl | bash" the rest of the script is waiting on stdin, and adb would eat it)
sh_tv() { "$ADB" -s "$SERIAL" shell "$1" < /dev/null 2>&1 | tr -d '\r'; }

mb() { local t=$(( $1 * 10 / 1048576 )); MB="$((t / 10)).$((t % 10))"; }
# download url file "label" [size]: with a progress bar; false if it failed.
download() {
    local url="$1" file="$2" label="$3" total="${4:-0}" pid size f fill bar q w=28 st
    rm -f "$file"
    curl -fsSL -A "Veil-installer" "$url" -o "$file" 2>/dev/null &
    pid=$!
    hide_cursor
    while kill -0 "$pid" 2>/dev/null; do
        size=0; [ -f "$file" ] && size=$( { wc -c < "$file"; } 2>/dev/null | tr -d ' '); size=${size:-0}
        if ((total > 0)); then f=$((size * 1000 / total)); ((f > 1000)) && f=1000; else f=0; fi
        fill=$((f * w / 1000)); bar=""
        for ((q = 0; q < w; q++)); do
            if ((q < fill)); then mix $LIME $TEAL $((q * 1000 / (w - 1))); fg $MR $MG $MB; bar+="$FG$G_HEAVY"; else bar+="$FAINT$G_LINE"; fi
        done
        FRAME=$((FRAME + 1)); shimmer "$label"
        mb "$size"; local a=$MB; mb "$total"
        W $'\r'"${E}[2K  $SHIM  $bar$R  $TXT$((f / 10))%$R  $DIM$a / $MB MB$R"
        sleep 0.08
    done
    wait "$pid"; st=$?
    spin_clear; show_cursor
    return $st
}

# Confetti bursting out from the middle, then gone.
burst() {
    local rows=8 cols=58 n=80 i f a sp xi yi k out frames=22
    local -a px py vx vy pc pg grid colors glyphs
    colors=("$LIME" "$TEAL" "$WHITE" "255 200 96" "190 160 255"); glyphs=('*' '+' "$G_DOT" "$G_BULLET" "$G_DEG")
    for ((i = 0; i < n; i++)); do
        a=$((RANDOM % 63)); sp=$((50 + RANDOM % 150))
        px[i]=$((cols * 50)); py[i]=$((rows * 50))
        vx[i]=$(( SIN[(a + 16) % 63] * sp * 24 / 10000 )); vy[i]=$(( SIN[a] * sp * 8 / 10000 - 50 ))
        pc[i]=${colors[RANDOM % 5]}; pg[i]=${glyphs[RANDOM % 5]}
    done
    hide_cursor
    for ((i = 0; i < rows; i++)); do WL; done
    for ((f = 0; f < frames; f++)); do
        grid=()
        for ((i = 0; i < n; i++)); do
            px[i]=$((px[i] + vx[i])); py[i]=$((py[i] + vy[i])); vy[i]=$((vy[i] + 9)); vx[i]=$((vx[i] * 93 / 100))
            xi=$((px[i] / 100)); yi=$((py[i] / 100)); ((py[i] < 0)) && yi=-1
            if ((xi >= 0 && xi < cols && yi >= 0 && yi < rows)); then mix ${pc[i]} $DARK $((f * 1000 / frames)); fg $MR $MG $MB; grid[yi * cols + xi]="$FG${pg[i]}"; fi
        done
        out="${E}[${rows}A"
        for ((yi = 0; yi < rows; yi++)); do
            out+=$'\r'"${E}[2K     "
            for ((xi = 0; xi < cols; xi++)); do out+="${grid[yi * cols + xi]:- }"; done
            out+="$R"$'\n'
        done
        W "$out"; sleep 0.03
    done
    up $rows
    show_cursor
}

# A rule of box-drawing lines from lime to teal: grad_rule left right width -> RULE
grad_rule() {
    local n=$(($3 + 2)) k g out=""
    for ((k = 0; k < n; k++)); do
        if ((k == 0)); then g=$1; elif ((k == n - 1)); then g=$2; else g=$G_LINE; fi
        mix $LIME $TEAL $((k * 1000 / (n - 1))); fg $MR $MG $MB; out+="$FG$g"
    done
    RULE="$out$R"
}
# A box with a lime-to-teal frame. Lines starting with "*" are headings (bold, gradient).
card() {
    local w=0 l t body lime teal
    for l in "$@"; do t=${l#\*}; ((${#t} > w)) && w=${#t}; done
    w=$((w + 6))
    fg $LIME; lime=$FG; fg $TEAL; teal=$FG
    hide_cursor
    grad_rule "$G_TL" "$G_TR" $w; WL "     $RULE"
    for l in "$@"; do
        if [ "${l:0:1}" = "*" ]; then t=${l:1}; grad "$t" "$LIME" "$TEAL"; body="$B$GRAD"; else t=$l; body="$TXT$t$R"; fi
        rep " " $((w - 3 - ${#t}))
        WL "     $lime$G_V$R   $body$REP$teal$G_V$R"
        sleep 0.03
    done
    grad_rule "$G_BL" "$G_BR" $w; WL "     $RULE"
    show_cursor
}
elapsed() {
    local t=$((SECONDS - STARTED))
    if ((t >= 60)); then TOOK="$((t / 60)) min $((t % 60)) s"; else TOOK="$t s"; fi
}
chime() {
    [ -n "${VEIL_QUIET:-}" ] && return
    if [ "$OS_ID" = macos ] && [ -f /System/Library/Sounds/Glass.aiff ]; then (afplay /System/Library/Sounds/Glass.aiff >/dev/null 2>&1 &)
    elif command -v canberra-gtk-play >/dev/null 2>&1; then (canberra-gtk-play -i complete >/dev/null 2>&1 &)
    elif command -v paplay >/dev/null 2>&1 && [ -f /usr/share/sounds/freedesktop/stereo/complete.oga ]; then (paplay /usr/share/sounds/freedesktop/stereo/complete.oga >/dev/null 2>&1 &)
    fi
}

# ---- QR code ----
# Minimal QR encoder: byte mode, error correction L, versions 1-5 (single block), mask 0. QR_N = size,
# QR_M[y * size + x] = 1 for dark. False if the text is too long.
GF_EXP=(); GF_LOG=()
x=1; for ((i = 0; i < 255; i++)); do GF_EXP[i]=$x; GF_LOG[x]=$i; x=$((x << 1)); ((x & 256)) && x=$((x ^ 0x11D)); done
gmul() { if (($1 == 0 || $2 == 0)); then GM=0; else GM=${GF_EXP[(GF_LOG[$1] + GF_LOG[$2]) % 255]}; fi; }
qr_put() { local i; for ((i = $2 - 1; i >= 0; i--)); do QB[NB]=$(( ($1 >> i) & 1 )); NB=$((NB + 1)); done; }
qr_set() { QR_M[$2 * QR_N + $1]=$3; QF[$2 * QR_N + $1]=1; }
qr_encode() {
    local text="$1" len=${#1} ver=1 i j k v c capb deg root f x y dx dy d ad right vert bitpos total idx upw fb fdata r size
    local -a cap ecw cw dv rem
    cap=(0 19 34 55 80 108); ecw=(0 7 10 15 20 26)
    while ((ver <= 5 && len + 2 > cap[ver])); do ver=$((ver + 1)); done
    ((ver > 5)) && return 1
    # Bits: mode 0100, 8-bit length, data, terminator, pad.
    QB=(); NB=0
    qr_put 4 4; qr_put $len 8
    for ((i = 0; i < len; i++)); do printf -v c '%d' "'${text:i:1}"; qr_put $c 8; done
    capb=$((cap[ver] * 8))
    k=$((capb - NB)); ((k > 4)) && k=4; qr_put 0 $k
    while ((NB % 8)); do QB[NB]=0; NB=$((NB + 1)); done
    for ((i = 0; NB < capb; i++)); do if ((i % 2 == 0)); then qr_put 236 8; else qr_put 17 8; fi; done
    for ((i = 0; i < cap[ver]; i++)); do v=0; for ((j = 0; j < 8; j++)); do v=$(( (v << 1) | QB[i * 8 + j] )); done; cw[i]=$v; done
    # Reed-Solomon.
    deg=${ecw[ver]}
    for ((i = 0; i < deg; i++)); do dv[i]=0; rem[i]=0; done
    dv[deg - 1]=1; root=1
    for ((i = 0; i < deg; i++)); do
        for ((j = 0; j < deg; j++)); do
            gmul ${dv[j]} $root; dv[j]=$GM
            ((j + 1 < deg)) && dv[j]=$((dv[j] ^ dv[j + 1]))
        done
        gmul $root 2; root=$GM
    done
    for ((i = 0; i < cap[ver]; i++)); do
        f=$((cw[i] ^ rem[0]))
        for ((j = 0; j < deg - 1; j++)); do rem[j]=${rem[j + 1]}; done; rem[deg - 1]=0
        for ((j = 0; j < deg; j++)); do gmul ${dv[j]} $f; rem[j]=$((rem[j] ^ GM)); done
    done
    for ((j = 0; j < deg; j++)); do cw[cap[ver] + j]=${rem[j]}; done

    size=$((17 + 4 * ver)); QR_N=$size
    QR_M=(); QF=()
    for ((i = 0; i < size * size; i++)); do QR_M[i]=0; QF[i]=0; done
    for ((i = 0; i < size; i++)); do qr_set 6 $i $((i % 2 == 0)); qr_set $i 6 $((i % 2 == 0)); done
    for c in "3 3" "$((size - 4)) 3" "3 $((size - 4))"; do
        set -- $c
        for ((dy = -4; dy <= 4; dy++)); do for ((dx = -4; dx <= 4; dx++)); do
            x=$(($1 + dx)); y=$(($2 + dy))
            ((x < 0 || y < 0 || x >= size || y >= size)) && continue
            ad=${dx#-}; d=${dy#-}; ((ad > d)) && d=$ad
            qr_set $x $y $((d != 2 && d != 4))
        done; done
    done
    if ((ver >= 2)); then
        k=$((4 * ver + 10))
        for ((dy = -2; dy <= 2; dy++)); do for ((dx = -2; dx <= 2; dx++)); do
            ad=${dx#-}; d=${dy#-}; ((ad > d)) && d=$ad
            qr_set $((k + dx)) $((k + dy)) $((d != 1))
        done; done
    fi
    # Format: level L (01), mask 0.
    fdata=8; r=$fdata
    for ((i = 0; i < 10; i++)); do r=$(( (r << 1) ^ ((r >> 9) * 0x537) )); done
    fb=$(( ((fdata << 10) | r) ^ 0x5412 ))
    for ((i = 0; i <= 5; i++)); do qr_set 8 $i $(( (fb >> i) & 1 )); done
    qr_set 8 7 $(( (fb >> 6) & 1 )); qr_set 8 8 $(( (fb >> 7) & 1 )); qr_set 7 8 $(( (fb >> 8) & 1 ))
    for ((i = 9; i < 15; i++)); do qr_set $((14 - i)) 8 $(( (fb >> i) & 1 )); done
    for ((i = 0; i < 8; i++)); do qr_set $((size - 1 - i)) 8 $(( (fb >> i) & 1 )); done
    for ((i = 8; i < 15; i++)); do qr_set 8 $((size - 15 + i)) $(( (fb >> i) & 1 )); done
    qr_set 8 $((size - 8)) 1
    # Data, zigzag from the bottom right; mask 0 = (x + y) even.
    bitpos=0; total=$(( ${#cw[@]} * 8 ))
    for ((right = size - 1; right >= 1; right -= 2)); do
        ((right == 6)) && right=5
        for ((vert = 0; vert < size; vert++)); do
            for ((j = 0; j < 2; j++)); do
                x=$((right - j))
                upw=$(( ((right + 1) & 2) == 0 ))
                if ((upw)); then y=$((size - 1 - vert)); else y=$vert; fi
                idx=$((y * size + x))
                ((QF[idx])) && continue
                d=0; ((bitpos < total)) && d=$(( (cw[bitpos >> 3] >> (7 - (bitpos & 7))) & 1 ))
                bitpos=$((bitpos + 1))
                QR_M[idx]=$(( d ^ ((x + y) % 2 == 0) ))
            done
        done
    done
    return 0
}

# ==== The TV =========================================================================================

# A small card about the TV that was found, with a glowing TV icon.
device_card() {
    local model="$1" release="$2" name sub size screen="" q i
    local -a icon info
    name=$(sh_tv "settings get global device_name")
    if [ -z "$name" ] || [ "$name" = null ] || [ "$name" = "$model" ]; then name=$model; sub=""; else sub=$model; fi
    size=$(sh_tv "wm size" | grep -oE '[0-9]+x[0-9]+' | head -1); size=${size/x/$G_X}
    for ((q = 0; q < 9; q++)); do mix $LIME $TEAL $((q * 1000 / 8)); fg $MR $MG $MB; screen+="$FG$G_BLOCK"; done
    rep "$G_LINE" 11; icon[0]="$FAINT$G_TL$REP$G_TR$R"
    icon[1]="$FAINT$G_V$R $screen$R $FAINT$G_V$R"
    icon[2]=${icon[1]}
    rep "$G_LINE" 4; icon[3]="$FAINT$G_BL$REP$G_DOWN$G_LINE$G_DOWN$REP$G_BR$R"
    rep "$G_DBL" 5; icon[4]="    $FAINT$REP$R   "
    info[0]="$B$TXT$name$R"
    if [ -n "$sub" ]; then info[1]="$DIM$sub$R"; else info[1]=""; fi
    info[2]="${TXT}Android $release$R"; [ -n "$size" ] && info[2]+="  $FAINT$G_DOT$R  $TXT$size$R"
    info[3]="$GREEN$G_ON$R ${DIM}connected over Wi-Fi$R"
    info[4]=""
    for ((i = 0; i < 5; i++)); do WL "  $FAINT$G_BAR$R    ${icon[i]}   ${info[i]}"; sleep 0.025; done
}

# The phone setup address, asked from Veil while its setup screen is open (only the ADB shell may ask). -> URL
get_setup_url() {
    local tries=$1 i reply
    URL=""
    hide_cursor
    for ((i = 0; i < tries; i++)); do
        if ((i % 6 == 0)); then
            reply=$(sh_tv "am broadcast -f 0x20 -n $PKG/.SettingsTransfer -a $PKG.SETUP_URL")
            URL=$(printf '%s' "$reply" | grep -oE 'result=1, data="http[^"]+"' | sed 's/^result=1, data="//; s/"$//')
            [ -n "$URL" ] && break
        fi
        spin_frame "Waiting for Veil to open on the TV"; sleep 0.15
    done
    spin_clear; show_cursor
    [ -n "$URL" ]
}

# Reads Veil's /api/state (JSON, from stdin) and prints the setup checklist: "1|0 <tab> label <tab> value".
SETUP_AWK='
function ws() { while (P <= L && index(" \t\r\n", substr(S, P, 1)) > 0) P++ }
function str(   c, n, out) {
    P++; out = ""
    while (P <= L) {
        c = substr(S, P, 1)
        if (c == "\\") { n = substr(S, P + 1, 1); if (n == "u") { out = out "?"; P += 6 } else { out = out (n == "n" || n == "t" ? " " : n); P += 2 }; continue }
        if (c == "\"") { P++; return out }
        out = out c; P++
    }
    return out
}
function val(path,   c, k, n, st) {
    ws(); c = substr(S, P, 1)
    if (c == "{") {
        P++; ws(); if (substr(S, P, 1) == "}") { P++; V[path] = "{}"; return }
        while (P <= L) { ws(); k = str(); ws(); P++; val(path == "" ? k : path "." k); ws(); c = substr(S, P, 1); P++; if (c != ",") return }
        return
    }
    if (c == "[") {
        P++; n = 0; ws(); if (substr(S, P, 1) == "]") { P++; return }
        while (P <= L) { val(path "[" n "]"); n++; ws(); c = substr(S, P, 1); P++; if (c != ",") return }
        return
    }
    if (c == "\"") { V[path] = str(); return }
    st = P; while (P <= L && index(",}] \t\r\n", substr(S, P, 1)) == 0) P++
    V[path] = substr(S, st, P - st)
}
function pick(list, id, field,   i, k) {
    for (i = 0; (list "[" i "].id") in V; i++) if (V[list "[" i "].id"] == id) return V[list "[" i "]." field]
    return ""
}
{ S = S $0 "\n" }
END {
    L = length(S); P = 1; val("")
    if (!("tracker.service" in V)) exit 1
    svc = pick("tracker.services", V["tracker.service"], "title")
    tc = V["tracker.connected"] == "true"
    tv = tc ? svc ", signed in" : (("tracker.code.user" in V) ? "signing in to " svc "..." : "not yet")
    mc = V["tmdb.connected"] == "true"
    mv = mc ? (V["tmdb.user"] != "" ? "signed in as " V["tmdb.user"] : "signed in") : "optional"
    pl = pick("player.players", V["player.id"], "title")
    dn = V["dns.on"] == "true"
    dv = dn ? (V["dns.provider"] == "nextdns" ? "NextDNS, on" : "AdGuard, on") : "off"
    th = pick("themes", V["theme"], "name")
    printf "%d\tContinue Watching\t%s\n", tc, tv
    printf "%d\tTMDB account\t%s\n", mc, mv
    printf "%d\tPlays shows with\t%s\n", pl != "", pl
    printf "%d\tAd blocking\t%s\n", dn, dv
    printf "1\tTheme\t%s\n", th
}'

# Waits while the phone setup is open, with a live checklist read from the TV's setup page (the same
# /api/state the phone uses). Ends when the TV closes its setup screen (Finish on the phone, or Skip on the
# TV), or when Enter is pressed. FINISHED = done or left.
wait_phone_setup() {
    local url="$1" base key tmp pid="" n=0 drawn=0 out l ok label value mark count=0 i
    local -a crow rows
    base=${url%%/\?*}; key=${url#*k=}
    tmp=$(mktemp "${TMPDIR:-/tmp}/veil.XXXXXX")
    FINISHED=""
    hide_cursor; raw
    while :; do
        if poll_key && [ "$KEY" = enter ]; then FINISHED=left; break; fi
        if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
            if wait "$pid"; then
                if l=$(awk "$SETUP_AWK" < "$tmp" 2>/dev/null) && [ -n "$l" ]; then
                    crow=(); count=0
                    while IFS=$'\t' read -r ok label value; do
                        if [ "$ok" = 1 ]; then mark="$GREEN$G_ON$R"; value="$TXT$value$R"; else mark="$FAINT$G_OFF$R"; value="$DIM$value$R"; fi
                        printf -v label '%-19s' "$label"
                        crow[count]="  $FAINT$G_BAR$R     $mark  $TXT$label$R$value"; count=$((count + 1))
                    done <<< "$l"
                fi
            elif ! sh_tv "am broadcast -f 0x20 -n $PKG/.SettingsTransfer -a $PKG.SETUP_URL" | grep -q "result=1"; then
                FINISHED=done; break
            fi
            pid=""
        fi
        if [ -z "$pid" ] && ((n % 12 == 0)); then
            curl -fsS -m 3 -H "X-Veil-Key: $key" "$base/api/state" -o "$tmp" 2>/dev/null &
            pid=$!
        fi
        n=$((n + 1))
        if ((count)); then rows=("${crow[@]}"); else rows=("  $FAINT$G_BAR$R     ${DIM}Opening the setup page...$R"); fi
        FRAME=$((FRAME + 1)); spin_dots; shimmer "Finish on your phone, Veil is waiting"
        rows[${#rows[@]}]="  $FAINT$G_BAR$R"
        rows[${#rows[@]}]="  $SPIN $SHIM  ${FAINT}Enter to skip$R"
        out=""
        ((drawn)) && out+="${E}[${drawn}A"
        for ((i = 0; i < ${#rows[@]}; i++)); do out+=$'\r'"${E}[2K${rows[i]}"$'\n'; done
        ((drawn > ${#rows[@]})) && out+="${E}[0J"
        W "$out"; drawn=${#rows[@]}
    done
    [ -n "$pid" ] && kill "$pid" 2>/dev/null
    rm -f "$tmp"
    # Keep the checklist, drop the waiting line.
    ((drawn)) && W "${E}[2A"$'\r'"${E}[0J"
    cooked; show_cursor
}

# The setup address as a QR code (dark on light, with a quiet zone), with the instructions beside it.
show_setup_qr() {
    local url="$1" n q=2 tot x y mx t bm top bot row=0 line fgl fgd bgl bgd side
    ((UTF)) || return 1
    qr_encode "$url" || return 1
    n=$QR_N; tot=$((n + 2 * q))
    fg 244 245 247; fgl=$FG; fg 14 16 20; fgd=$FG; bgc 244 245 247; bgl=$BG; bgc 14 16 20; bgd=$BG
    rail
    hide_cursor
    for ((y = 0; y < tot; y += 2)); do
        line="  $FAINT$G_BAR$R   "
        for ((x = 0; x < tot; x++)); do
            mx=$((x - q)); t=$((y - q)); bm=$((y + 1 - q))
            top=0; bot=0
            ((mx >= 0 && mx < n && t >= 0 && t < n)) && top=${QR_M[t * n + mx]}
            ((mx >= 0 && mx < n && bm >= 0 && bm < n)) && bot=${QR_M[bm * n + mx]}
            if ((top)); then line+=$fgd; else line+=$fgl; fi
            if ((bot)); then line+=$bgd; else line+=$bgl; fi
            line+=$G_HALF
        done
        line+=$R
        side=""
        case $row in
            1) grad "Finish on your phone" "$LIME" "$TEAL"; side="$B$GRAD" ;;
            3) side="${TXT}Scan this code with your phone's camera$R" ;;
            4) side="${TXT}(or the same code on the TV).$R" ;;
            6) side="${DIM}Your phone needs to be on the same Wi-Fi.$R" ;;
            8) side="${DIM}Or open this address on any device:$R" ;;
            9) side="${E}]8;;$url${E}\\$ACC$url$R${E}]8;;${E}\\" ;;
        esac
        [ -n "$side" ] && line+="     $side"
        WL "$line"; row=$((row + 1))
        sleep 0.022
    done
    show_cursor
    return 0
}

get_adb() {
    if [ -x "$ADB" ]; then good "Google's adb tool is ready"; return; fi
    local os total
    case "$(uname -s)" in Darwin) os=darwin ;; Linux) os=linux ;; *) fail "This installer works on macOS and Linux (this is $(uname -s))." ;; esac
    if [ "$os" = linux ] && [ "$(uname -m)" != x86_64 ]; then fail "Google's adb for Linux only runs on x86_64 computers."; fi
    command -v unzip >/dev/null 2>&1 || fail "The installer needs 'unzip'. Install it (for example: sudo apt install unzip) and run it again."
    mkdir -p "$DIR"
    local url="https://dl.google.com/android/repository/platform-tools-latest-$os.zip"
    total=$(curl -fsSLI "$url" 2>/dev/null | tr -d '\r' | awk 'tolower($1) == "content-length:" { n = $2 } END { print n + 0 }')
    download "$url" "$DIR/platform-tools.zip" "Getting Google's adb tool" "$total" || fail "Couldn't download Google's adb tool. Check the internet connection and run the installer again."
    (cd "$DIR" && unzip -qo platform-tools.zip && rm -f platform-tools.zip) || fail "Couldn't unpack Google's adb tool."
    good "Downloaded Google's adb tool"
}

find_mdns() { # type -> MDNS
    run_adb "" 10 mdns services
    MDNS=$(printf '%s\n' "$OUT" | grep "$1" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+:[0-9]+' | head -1)
}

wait_authorized() {
    local i
    info "If the TV asks 'Allow debugging?', tick 'Always allow' and choose Allow."
    hide_cursor
    for ((i = 0; i < 300; i++)); do
        if ((i % 8 == 0)) && [ "$("$ADB" -s "$1" get-state < /dev/null 2>/dev/null | tr -d '\r')" = device ]; then spin_clear; show_cursor; return 0; fi
        spin_frame "Waiting for the TV to allow this computer"
        sleep 0.15
    done
    spin_clear; show_cursor
    return 1
}

connect_tv() {
    local pair="" target="" ip try i release
    info "On the TV, open Settings > Developer options (often under System or Device Preferences)."
    info "Not there? Settings > System > About, then click 'Build' 7 times."
    rail
    select_one "What does Developer options have?" "Wireless debugging (with a pairing code)" "USB debugging, Network debugging or ADB debugging"
    rail
    if [ "$CHOSEN" = 0 ]; then
        pause_until "On the TV: Wireless debugging > On > Pair device with pairing code"
        run_adb "Starting adb" 0 start-server
        hide_cursor
        for ((i = 0; i < 40; i++)); do
            if ((i % 5 == 0)); then find_mdns tls-pairing; pair=$MDNS; [ -n "$pair" ] && break; fi
            spin_frame "Looking for the TV on your network"; sleep 0.15
        done
        spin_clear; show_cursor
        if [ -n "$pair" ]; then good "Found the TV at $pair"
        else ask "The IP address and port shown under the pairing code" "like 192.168.x.x:37123"; pair=$ANSWER; fi
        rail
        # A wrong code isn't the end: up to three tries (adb itself may wait forever, hence the time limit).
        for try in 1 2 3; do
            ask_code "The pairing code"
            run_adb "Pairing" 20 pair "$pair" "$CODE"
            case "$OUT" in *"Successfully paired"*) break ;; esac
            [ "$try" = 3 ] && fail "Pairing didn't work. On the TV, open 'Pair device with pairing code' again and run the installer again."
            warn "That code didn't work. Check the code on the TV (it changes if the pairing screen was reopened)."
            # The pairing screen may have been reopened, with a new port: look again.
            find_mdns tls-pairing; [ -n "$MDNS" ] && pair=$MDNS
            rail
        done
        good "Paired with the TV"
        ip=${pair%%:*}
        hide_cursor
        for ((i = 0; i < 60; i++)); do
            if ((i % 5 == 0)); then find_mdns tls-connect; case "$MDNS" in "$ip":*) target=$MDNS; break ;; esac; fi
            spin_frame "Connecting"; sleep 0.15
        done
        spin_clear; show_cursor
        if [ -z "$target" ]; then
            rail
            ask "The IP address and port at the top of the Wireless debugging screen" "like $ip:41234"; target=$ANSWER
        fi
    else
        info "Turn on USB debugging (or Network / ADB debugging). The TV's IP address is under Settings > Network."
        rail
        ask "The TV's IP address" "like 192.168.x.x"; target="$ANSWER:5555"
    fi
    run_adb "Connecting to $target" 15 connect "$target"
    case "$OUT" in *connected*) ;; *) fail "Couldn't connect to $target ($OUT). Is this computer on the same network as the TV?" ;; esac
    wait_authorized "$target" || fail "The TV didn't allow the connection. Run the installer again and choose Allow on the TV."
    SERIAL=$target
    tv_info
    MODEL=$TV_NAME
    SDK=$(sh_tv "getprop ro.build.version.sdk")
    release=$(sh_tv "getprop ro.build.version.release")
    good "Connected"
    device_card "$TV_NAME" "$release"
    [ "$SDK" -ge 28 ] 2>/dev/null || fail "Veil needs Android 9 or newer; this TV has Android $release."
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
    rail
    if [ -n "$line" ]; then
        name=$(printf '%s' "$line" | cut -f2); count=$(printf '%s' "$line" | cut -f3)
        WL "  $GREEN$G_ON$R  $B${TXT}Works on your $name$R"
        info "Veil is installed and running on $count TVs like yours."
        rail
    fi
    WL "  $ACC$G_ACTIVE$R  $B${TXT}Help others with the same TV?$R"
    info "When it's finished, the installer can send one anonymous report. Only this:"
    info "  $TXT$TV_NAME$DIM $G_DOT Android $ANDROID $G_DOT the Veil version $G_DOT $OS_NAME $G_DOT whether it worked"
    info "  (or the step where it stopped), and a random number so your TV is counted only once."
    info "Never sent: your name, accounts, Wi-Fi, apps or what you watch. IP addresses aren't stored."
    info "Details: trbrnt.github.io/Veil/#install-reports"
    rail
    select_one "Send an anonymous install report?" "Yes, send the report" "No, don't send anything"
    if [ "$CHOSEN" = 0 ]; then REPORT=yes; REPORT_ID=$(report_id); fi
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

# ---- Backups ----

# The TV's own launcher (skipping Veil, setup/recovery screens and the fallback), for backups taken while an
# older Veil is already installed: "original settings" must never point back at Veil.
stock_home() {
    sh_tv "cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.HOME" |
        sed 's/^ *//' | grep -E '^[A-Za-z0-9_.]+/[A-Za-z0-9_.$]+$' | grep -v -F "$PKG" | grep -viE 'setup|recovery|fallback' | head -1
}

# A copy of the backup also lives on the TV, in a folder only ADB can reach that stays when Veil is removed,
# so Remove can restore the TV from any computer or phone, not only the one that installed Veil. The same file
# and format as install.ps1 and the phone app.
TV_BACKUP=/data/local/tmp/veil-backup.txt
# One argument for the TV's shell, exactly as written (spaces, $ and quotes included).
tv_quote() { local s=$1; s=${s//\'/\'\\\'\'}; printf "'%s'" "$s"; }
read_tv_backup() {
    local t; t=$(sh_tv "cat $TV_BACKUP 2>/dev/null")
    case "$t" in *private_dns_mode=*) printf '%s\n' "$t" ;; *) return 1 ;; esac
}
save_tv_backup() {
    local line quoted=""
    while IFS= read -r line || [ -n "$line" ]; do [ -n "$line" ] && quoted="$quoted $(tv_quote "$line")"; done < "$1"
    sh_tv "printf '%s\\n'$quoted > $TV_BACKUP" >/dev/null
}

backup_tv() {
    local f t; f="$DIR/tv-backup-$(tv_id).txt"
    if [ -f "$f" ]; then
        read_tv_backup >/dev/null || save_tv_backup "$f"   # saved before the TV kept its own copy
        good "The TV's original settings are saved (from an earlier run)"; return
    fi
    if t=$(read_tv_backup); then
        mkdir -p "$DIR"; printf '%s\n' "$t" > "$f"
        good "The TV's original settings are saved (on the TV, from an earlier install)"; return
    fi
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
    mkdir -p "$DIR"
    {
        echo "model=$(sh_tv 'getprop ro.product.model')"
        echo "home_role=$role"
        echo "home_activity=$act"
        echo "screensaver_components=$saver"
        echo "enabled_accessibility_services=$list"
        echo "accessibility_enabled=$on"
        echo "private_dns_mode=$mode"
        echo "private_dns_specifier=$host"
    } > "$f"
    save_tv_backup "$f"
    good "Saved the TV's current settings, so everything can be undone"
}

# This computer's backup of the TV, else the copy on the TV itself (into BACKUP; empty when there's none).
load_backup() {
    local f; f="$DIR/tv-backup-$(tv_id).txt"
    if [ -f "$f" ]; then BACKUP=$(cat "$f"); else BACKUP=$(read_tv_backup) || BACKUP=""; fi
}
backup_value() { printf '%s\n' "$BACKUP" | grep "^$1=" | head -1 | cut -d= -f2-; }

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

# ---- Install / remove ----

# The newest published release by version number, betas included (drafts are never listed).
get_release() {
    local api json tag hdr="Accept: application/vnd.github+json"
    if [ -n "${VEIL_VERSION:-}" ]; then api="https://api.github.com/repos/$REPO/releases/tags/v$VEIL_VERSION"
    else
        json=$(curl -fsSL -A "Veil-installer" -H "$hdr" "https://api.github.com/repos/$REPO/releases?per_page=20") ||
            fail "Couldn't reach GitHub. Check the internet connection and run the installer again."
        tag=$(printf '%s' "$json" | grep -o '"tag_name": *"v\{0,1\}[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*"' | sed 's/.*"\([^"]*\)"$/\1/' |
            awk -F. '{ m = $1; sub(/^v/, "", m); printf "%d %s\n", m * 10000 + $2 * 100 + $3, $0 }' | sort -n | tail -1 | cut -d' ' -f2)
        [ -n "$tag" ] || fail "There's no Veil release on GitHub yet."
        api="https://api.github.com/repos/$REPO/releases/tags/$tag"
    fi
    json=$(curl -fsSL -A "Veil-installer" -H "$hdr" "$api") || fail "Couldn't reach GitHub. Check the internet connection and run the installer again."
    REL_TAG=$(printf '%s' "$json" | grep -o '"tag_name": *"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
    REL_URL=$(printf '%s' "$json" | grep -o '"browser_download_url": *"[^"]*\.apk"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
    REL_SHA=$(printf '%s' "$json" | grep -o '"digest": *"sha256:[0-9a-f]*"' | head -1 | sed 's/.*sha256:\([0-9a-f]*\)"$/\1/')
    # The size listed with the .apk (for the progress bar).
    REL_SIZE=$(printf '%s' "$json" | grep -oE '"name": *"[^"]*"|"size": *[0-9]+' |
        awk '/"name"/ { apk = ($0 ~ /\.apk"$/) } /"size"/ && apk { gsub(/[^0-9]/, ""); print; exit }')
    [ -n "$REL_URL" ] || fail "The release has no APK file."
    REL_NAME=${REL_URL##*/}
}
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }

install_veil() {
    local apk ver installed settings="" expect=0 setup_asked=0 home_direct=true started=false qr=0 q
    section 3 "Install"
    STAGE=download
    if [ -n "${VEIL_APK:-}" ]; then
        [ -f "$VEIL_APK" ] || fail "VEIL_APK points to a file that doesn't exist: $VEIL_APK"
        apk=$VEIL_APK; ver="test build"
        warn "Installing a local test file instead of the GitHub release"
    else
        get_release
        mkdir -p "$DIR"
        apk="$DIR/$REL_NAME"; ver=$REL_TAG
        download "$REL_URL" "$apk" "Downloading Veil $ver" "${REL_SIZE:-0}" || fail "Downloading Veil failed. Check the internet connection and run the installer again."
        if [ -n "$REL_SHA" ] && [ "$(sha256 "$apk")" != "$REL_SHA" ]; then rm -f "$apk"; fail "The download was damaged (checksum mismatch). Run the installer again."; fi
        good "Downloaded Veil $ver $G_DOT checksum verified"
        printf '%s' "$ver" | grep -qE '^v?[0-9]{1,2}\.[0-9]{1,3}\.[0-9]{1,3}$' && VER_SENT=$ver
    fi
    STAGE=backup
    backup_tv
    if sh_tv "pm list packages $PKG" | grep -qx "package:$PKG"; then installed=1; KIND=update; else installed=0; KIND=install; fi
    STAGE=install
    rail
    if ((installed)); then q="Update Veil on the TV to $ver?"; else q="Install Veil $ver on the TV?"; fi
    confirm "$q" || fail "Stopped. Nothing was installed."

    ((installed)) || expect=1
    run_adb "Installing Veil" 0 -s "$SERIAL" install -r "$apk"
    if printf '%s' "$OUT" | grep -qE "INSTALL_FAILED_UPDATE_INCOMPATIBLE|signatures do not match"; then
        rail
        warn "This TV has a Veil that was built on another computer. It has to be replaced."
        if settings=$(export_settings); then good "Saved its settings (sign-ins and API keys stay private: you reconnect them on your phone)"
        else settings=""; info "That Veil is too old to save its settings; you'll pick them again on your phone."; fi
        rail
        confirm "Replace it with the official Veil?" || fail "Stopped. The old Veil is still installed."
        run_adb "Removing the old Veil" 0 -s "$SERIAL" uninstall "$PKG"
        run_adb "Installing Veil" 0 -s "$SERIAL" install "$apk"
        expect=1
        printf '%s' "$OUT" | grep -q Success || fail "Installing failed: $OUT"
        [ -n "$settings" ] && import_settings "$settings" && good "Settings restored"
    elif printf '%s' "$OUT" | grep -q INSTALL_FAILED_VERSION_DOWNGRADE; then
        good "This TV already has a newer Veil"
    elif ! printf '%s' "$OUT" | grep -q Success; then
        fail "Installing failed: $OUT"
    fi
    good "Veil is installed"

    section 4 "Set up"
    STAGE=setup
    hide_cursor; spin_frame "Setting things up"
    sh_tv "pm grant $PKG android.permission.WRITE_SECURE_SETTINGS" >/dev/null
    sh_tv "pm grant $PKG android.permission.RECORD_AUDIO" >/dev/null
    sh_tv "appops set $PKG REQUEST_INSTALL_PACKAGES allow" >/dev/null
    sh_tv "cmd notification allow_listener $PKG/$PKG.MediaListener" >/dev/null
    spin_clear; show_cursor
    good "Permissions $G_DOT ad blocking, visualizer, now playing, updates"
    local list new; list=$(sh_tv "settings get secure enabled_accessibility_services")
    case "$list" in *"$A11Y"*) ;; *)
        if [ -z "$list" ] || [ "$list" = null ]; then new="$A11Y"; else new="$list:$A11Y"; fi
        sh_tv "settings put secure enabled_accessibility_services $new" >/dev/null ;;
    esac
    sh_tv "settings put secure accessibility_enabled 1" >/dev/null
    good "Home button helper"
    [ "$SDK" -ge 29 ] && sh_tv "cmd role add-role-holder --user 0 android.app.role.HOME $PKG" >/dev/null
    sh_tv "cmd package set-home-activity --user 0 $PKG/.MainActivity" >/dev/null
    sh_tv "settings put secure screensaver_components $PKG/$PKG.VeilDream" >/dev/null
    good "Home screen and screensaver"
    if ! sh_tv "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME" | grep -q "$PKG"; then
        home_direct=false
        info "This TV opens its own home screen first; Veil takes over when you press Home (a short flash is normal)."
    fi
    # Open Veil on its phone setup screen (every install from here, updates included; Veil's own updates don't).
    sh_tv "am broadcast -f 0x20 -n $PKG/.SettingsTransfer -a $PKG.OPEN_SETUP" | grep -q "result=1" && setup_asked=1
    sh_tv "am start -a android.intent.action.MAIN -c android.intent.category.HOME" >/dev/null
    elapsed
    if ((expect || setup_asked)); then get_setup_url 70; else get_setup_url 20; fi
    [ -n "$URL" ] && show_setup_qr "$URL" && qr=1
    FINISHED=""
    if ((qr)); then
        rail
        wait_phone_setup "$URL"
        if [ "$FINISHED" = done ]; then good "Phone setup finished"; else info "You can finish the setup on your phone any time; the TV keeps the code on screen."; fi
        elapsed
    fi
    STEP_AT=$((${#STEP_NAMES[@]} + 1)); draw_header
    rail
    WL "  $ACC$G_END$R  $B${TXT}Veil is ready$R  ${DIM}in $TOOK$R"
    WL
    chime
    burst
    local n1 n2
    if [ "$FINISHED" = done ]; then n1="Everything is set up. Pick up the remote"; n2="and enjoy your new home screen."
    elif ((qr)); then n1="Scan the code above, or the one on the TV,"; n2="to finish choosing your tracker, theme and more."
    elif ((expect || setup_asked)); then n1="Look at your TV: scan the code on the screen"; n2="with your phone to finish setting Veil up."
    else n1="Your settings and sign-ins are as they were."; n2="Open the Veil menu > Set up from your phone to change them."; fi
    card "*Veil is ready" "Installed on your $MODEL in $TOOK." "" "$n1" "$n2" "" "Veil updates itself from now on. To remove it," "run this installer again and choose Remove."
    if [ "$REPORT" = yes ]; then
        # Started = Veil answered on the TV (gave its setup address, or is running).
        if [ -n "$URL" ] || [ -n "$(sh_tv "pidof $PKG")" ]; then started=true; fi
        send_report ok "" "$started" "$home_direct" && { WL; WL "  ${DIM}Thanks: the anonymous install report was sent.$R"; }
    fi
    WL
}

remove_veil() {
    local v k list left
    load_backup
    section 3 "Restore"
    [ -n "$BACKUP" ] || warn "No saved settings for this TV. Veil's own changes are undone; the rest stays as it is."
    confirm "Remove Veil and restore the TV's original settings?" no || fail "Stopped. Nothing was changed."
    hide_cursor; spin_frame "Restoring the TV"
    if [ -n "$BACKUP" ]; then
        v=$(backup_value home_role); [ -n "$v" ] && [ "$SDK" -ge 29 ] && sh_tv "cmd role add-role-holder --user 0 android.app.role.HOME $v" >/dev/null
        v=$(backup_value home_activity); case "$v" in */*) sh_tv "cmd package set-home-activity --user 0 $v" >/dev/null ;; esac
        v=$(backup_value screensaver_components)
        if [ -n "$v" ] && [ "$v" != null ]; then sh_tv "settings put secure screensaver_components $v" >/dev/null; else sh_tv "settings delete secure screensaver_components" >/dev/null; fi
        for k in private_dns_mode private_dns_specifier; do
            v=$(backup_value $k)
            if [ -n "$v" ] && [ "$v" != null ]; then sh_tv "settings put global $k $v" >/dev/null; else sh_tv "settings delete global $k" >/dev/null; fi
        done
    else
        # Nothing saved anywhere: undo what is clearly Veil's (its ad blocking, its screensaver), so the TV isn't
        # left filtering through Veil's DNS with no Veil to switch it off.
        if [ "$(sh_tv 'settings get global private_dns_mode')" = hostname ] &&
            sh_tv 'settings get global private_dns_specifier' | grep -q -x -E 'dns\.adguard-dns\.com|[A-Za-z0-9]+\.dns\.nextdns\.io'; then
            sh_tv "settings put global private_dns_mode opportunistic" >/dev/null
            sh_tv "settings delete global private_dns_specifier" >/dev/null
        fi
        case "$(sh_tv 'settings get secure screensaver_components')" in *"$PKG"*) sh_tv "settings delete secure screensaver_components" >/dev/null ;; esac
    fi
    list=$(sh_tv "settings get secure enabled_accessibility_services")
    left=$(printf '%s' "$list" | tr ':' '\n' | grep -v -x -e "$A11Y" -e null -e '' | paste -sd: -)
    if [ -n "$left" ]; then sh_tv "settings put secure enabled_accessibility_services $left" >/dev/null
    else sh_tv "settings delete secure enabled_accessibility_services" >/dev/null; sh_tv "settings put secure accessibility_enabled 0" >/dev/null; fi
    sh_tv "cmd notification disallow_listener $PKG/$PKG.MediaListener" >/dev/null
    spin_clear; show_cursor
    run_adb "Removing Veil" 0 -s "$SERIAL" uninstall "$PKG"
    sh_tv "am start -a android.intent.action.MAIN -c android.intent.category.HOME" >/dev/null
    good "Veil is removed and the TV's settings are back"
    STEP_AT=$((${#STEP_NAMES[@]} + 1)); draw_header
    WL "  $ACC$G_END$R  ${TXT}All done$R"
    WL
}

# ==== Main ===========================================================================================

finish() {
    unpin
    cooked
    W "${E}[?25h$R"
    [ -x "$ADB" ] && "$ADB" kill-server < /dev/null >/dev/null 2>&1
}
trap finish EXIT
trap 'exit 130' INT TERM

# Everything runs from main, called on the last line: with "curl | bash", bash has then read the whole script.
main() {
if ! { : < /dev/tty; } 2>/dev/null; then echo "Please run the Veil installer in a terminal window."; exit 1; fi
STARTED=$SECONDS
W "${E}]0;Veil installer"$'\a'
W "${E}[2J${E}[3J${E}[H"
logo
WL "  $FAINT$G_TOP$R  $B${TXT}veil installer$R"
rail
IDLE=1
select_one "What would you like to do?" "Install or update Veil" "Remove Veil and restore the TV"
IDLE=0; snow_clear
CHOICE=$CHOSEN
if ((CHOICE == 0)); then STEPS=4; pin_header "Prepare" "Connect" "Install" "Set up"; else STEPS=3; pin_header "Prepare" "Connect" "Restore"; fi
if ((CHOICE == 0)); then WL "  $FAINT$G_TOP$R  $B${TXT}Installing Veil$R"; else WL "  $FAINT$G_TOP$R  $B${TXT}Removing Veil$R"; fi
section 1 "Prepare"
get_adb
section 2 "Connect to your TV"
connect_tv
if ((CHOICE == 0)); then ask_report; install_veil; else remove_veil; fi
}

[ -n "${VEIL_SOURCE_ONLY:-}" ] || main
