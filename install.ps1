# Veil installer for Windows. Open source: https://github.com/trbrnt/Veil
#
# Run it from PowerShell (no admin needed):
#     irm https://trbrnt.github.io/Veil/install.ps1 | iex
#
# It connects to your TV over Wi-Fi (Android's wireless or network debugging), installs the latest official
# Veil release from GitHub, and sets it up. It asks before every change on the TV, saves the TV's own
# settings first so everything can be undone, and offers "Remove Veil" in the same menu. An older Veil that
# was built on another computer is replaced (its settings are kept; sign-ins are reconnected on the phone).
# Nothing is installed on this computer except a folder with Google's adb tool and your backups:
#     %LOCALAPPDATA%\Veil-installer
#
# For testing a specific release: $env:VEIL_VERSION = "3.0.0" before running it.
# For testing a local build: $env:VEIL_APK = "C:\path\to\veil.apk" (installed instead of downloading).
#
# This file is plain ASCII on purpose (special characters are built with [char]), so it reads the same
# however it's downloaded.

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Repo = "trbrnt/Veil"
$Pkg = "dev.veil.launcher"
$Dir = "$env:LOCALAPPDATA\Veil-installer"
$AdbExe = "$Dir\platform-tools\adb.exe"
$A11y = "$Pkg/$Pkg.HomeButtonService"
$Script:Serial = $null

# ==== Look ===========================================================================================

# Colours and cursor control need "virtual terminal" mode; Windows Terminal has it, the classic console
# gets it switched on here.
try {
    Add-Type -Namespace VeilUi -Name Con -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern System.IntPtr GetStdHandle(int h);
[DllImport("kernel32.dll")] public static extern bool GetConsoleMode(System.IntPtr h, out int m);
[DllImport("kernel32.dll")] public static extern bool SetConsoleMode(System.IntPtr h, int m);
'@ -ErrorAction SilentlyContinue
    $h = [VeilUi.Con]::GetStdHandle(-11); $m = 0
    if ([VeilUi.Con]::GetConsoleMode($h, [ref]$m)) { [void][VeilUi.Con]::SetConsoleMode($h, $m -bor 4) }
} catch {}
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

# The finish chime: three soft bell notes, synthesised here (no sound file). VEIL_QUIET=1 turns it off.
try {
    Add-Type -Namespace VeilUi -Name Chime -MemberDefinition @'
public static void Play() {
    int rate = 22050, n = (int)(rate * 1.6);
    var ms = new System.IO.MemoryStream(); var w = new System.IO.BinaryWriter(ms);
    w.Write("RIFF".ToCharArray()); w.Write(36 + n * 2); w.Write("WAVEfmt ".ToCharArray()); w.Write(16);
    w.Write((short)1); w.Write((short)1); w.Write(rate); w.Write(rate * 2); w.Write((short)2); w.Write((short)16);
    w.Write("data".ToCharArray()); w.Write(n * 2);
    double[] f = { 659.25, 987.77, 1318.51 }; double[] at = { 0.0, 0.11, 0.22 };
    for (int i = 0; i < n; i++) {
        double t = (double)i / rate, v = 0;
        for (int k = 0; k < 3; k++) {
            double u = t - at[k]; if (u < 0) continue;
            double env = System.Math.Exp(-u * 4.2) * System.Math.Min(1.0, u * 300);
            v += env * (System.Math.Sin(2 * System.Math.PI * f[k] * u) + 0.25 * System.Math.Sin(4 * System.Math.PI * f[k] * u) + 0.08 * System.Math.Sin(6.01 * System.Math.PI * f[k] * u)) * 0.2;
        }
        w.Write((short)(System.Math.Max(-1.0, System.Math.Min(1.0, v)) * 26000));
    }
    ms.Position = 0;
    new System.Media.SoundPlayer(ms).Play();
}
'@ -ErrorAction SilentlyContinue
} catch {}
function Chime { if (-not $env:VEIL_QUIET) { try { [VeilUi.Chime]::Play() } catch {} } }

$E = [char]27
function Rgb($r, $g, $b) { "$E[38;2;${r};${g};${b}m" }
$R = "$E[0m"; $B = "$E[1m"
$Acc = Rgb 217 255 107      # Veil's accent
$Txt = Rgb 244 245 247
$Dim = Rgb 128 135 150
$Faint = Rgb 72 78 92
$Red = Rgb 255 128 116
$Amber = Rgb 255 200 96
$Green = Rgb 123 228 149
$cLime = @(217, 255, 107); $cTeal = @(94, 240, 194); $cWhite = @(255, 255, 255); $cSilver = @(150, 156, 170)
function Mix($a, $b, [double]$t) {
    if ($t -lt 0) { $t = 0 } elseif ($t -gt 1) { $t = 1 }
    @([int]($a[0] + ($b[0] - $a[0]) * $t), [int]($a[1] + ($b[1] - $a[1]) * $t), [int]($a[2] + ($b[2] - $a[2]) * $t))
}
function RgbA($c) { Rgb $c[0] $c[1] $c[2] }
# Text with a colour gradient across it.
function Grad([string]$text, $c1, $c2) {
    $sb = New-Object Text.StringBuilder; $n = [Math]::Max(1, $text.Length - 1)
    for ($i = 0; $i -lt $text.Length; $i++) { [void]$sb.Append((RgbA (Mix $c1 $c2 ($i / $n)))).Append($text[$i]) }
    $sb.Append($R).ToString()
}
$Rng = New-Object Random

$G = @{
    Top = [char]0x250C; Bar = [char]0x2502; End = [char]0x2514; Line = [char]0x2500; Heavy = [char]0x2501
    Active = [char]0x25C6; Done = [char]0x25C7; On = [char]0x25CF; Off = [char]0x25CB
    Warn = [char]0x25B2; Fail = [char]0x25A0; Arrow = [char]0x203A; Dot = [char]0x00B7
    TL = [char]0x256D; TR = [char]0x256E; BL = [char]0x2570; BR = [char]0x256F; V = [char]0x2502
}

function W($s) { [Console]::Write($s) }
function WL($s = "") { [Console]::WriteLine($s) }
function Up($n) { if ($n -gt 0) { W "$E[${n}A`r$E[0J" } }
function HideCursor { W "$E[?25l" }
function ShowCursor { W "$E[?25h" }

function Rail { WL "  $Faint$($G.Bar)$R" }
function Info($t) { WL "  $Faint$($G.Bar)$R  $Dim$t$R" }
function Done($t) {
    W "  $(RgbA $cWhite)$($G.Active)$R  $B$(RgbA $cWhite)$t$R"; Start-Sleep -Milliseconds 55
    WL "`r$E[2K  $Green$($G.Done)$R  $Txt$t$R"
}
function Warn($t) { WL "  $Amber$($G.Warn)$R  $Amber$t$R" }
function Fail($t) { WL "  $Faint$($G.Bar)$R"; WL "  $Red$($G.Fail)$R  $Red$t$R"; WL "  $Faint$($G.End)$R"; throw "stop" }

# "VEIL" in block letters (# = full block, the rest are box-drawing pieces), plus Veil's lime full stop.
$LogoMap = @{ '#' = [char]0x2588; '7' = [char]0x2557; '|' = [char]0x2551; 'F' = [char]0x2554; '=' = [char]0x2550; 'J' = [char]0x255D; 'L' = [char]0x255A }
$LogoRows = @(
    "##7   ##7#######7##7##7         ",
    "##|   ##|##F====J##|##|         ",
    "##|   ##|#####7  ##|##|         ",
    "L##7 ##FJ##F==J  ##|##|         ",
    " L####FJ #######7##|#######7 ##7",
    "  L===J  L======JL=JL======J L=J"
)
$LogoShades = @(@(250, 251, 253), @(232, 235, 241), @(210, 215, 225), @(186, 192, 205), @(160, 167, 182), @(120, 127, 143))

# One frame of the logo; $hi is where the diagonal light sweep is (far away = no sweep).
function Logo-Frame([double]$hi) {
    $sb = New-Object Text.StringBuilder
    for ($i = 0; $i -lt $LogoRows.Count; $i++) {
        [void]$sb.Append("    ")
        $chars = $LogoRows[$i].ToCharArray()
        for ($j = 0; $j -lt $chars.Length; $j++) {
            $ch = [string]$chars[$j]
            if ($ch -eq " ") { [void]$sb.Append(" "); continue }
            $base = if ($j -ge 29) { $cLime } else { $LogoShades[$i] }
            $d = [Math]::Abs(($j + $i * 1.6) - $hi)
            $col = if ($d -lt 5) { Mix $base $(if ($j -ge 29) { $cWhite } else { @(236, 255, 190) }) (1 - $d / 5) } else { $base }
            [void]$sb.Append((RgbA $col)).Append($LogoMap[$ch])
        }
        [void]$sb.Append($R).Append("`n")
    }
    W $sb.ToString()
}

function Logo {
    HideCursor
    WL ""
    $h = $LogoRows.Count; $wd = $LogoRows[0].Length
    $noise = @([char]0x2591, [char]0x2592, [char]0x2593)
    # Each block settles at its own moment, roughly left to right; before that it flickers as static.
    $settle = New-Object 'int[,]' $h, $wd
    for ($i = 0; $i -lt $h; $i++) { for ($j = 0; $j -lt $wd; $j++) { $settle[$i, $j] = [int]($j * 0.6 + $Rng.Next(0, 10)) } }
    for ($f = 0; $f -le 30; $f++) {
        $sb = New-Object Text.StringBuilder
        for ($i = 0; $i -lt $h; $i++) {
            [void]$sb.Append("    ")
            $chars = $LogoRows[$i].ToCharArray()
            for ($j = 0; $j -lt $wd; $j++) {
                $ch = [string]$chars[$j]; $at = $settle[$i, $j]
                if ($ch -eq " " -or $f -lt $at - 7) { [void]$sb.Append(" ") }
                elseif ($f -ge $at) {
                    $base = if ($j -ge 29) { $cLime } else { $LogoShades[$i] }
                    # Just landed: a white flash that fades into the letter's colour.
                    [void]$sb.Append((RgbA (Mix $cWhite $base (($f - $at) / 3)))).Append($LogoMap[$ch])
                } else {
                    [void]$sb.Append((RgbA (Mix $cTeal $cLime $Rng.NextDouble()))).Append($noise[$Rng.Next(3)])
                }
            }
            [void]$sb.Append($R).Append("`n")
        }
        W $sb.ToString(); W "$E[${h}A"; Start-Sleep -Milliseconds 16
    }
    for ($hi = -8; $hi -le 46; $hi += 2.5) { Logo-Frame $hi; W "$E[${h}A"; Start-Sleep -Milliseconds 14 }
    Logo-Frame -100
    WL ""
    # The tagline types itself out, with a blinking cursor at the end.
    $tag = "A calmer, private home screen for Android TV"
    $cur = [char]0x258C
    W "    $Txt"
    for ($k = 0; $k -lt $tag.Length; $k += 2) { W $tag.Substring($k, [Math]::Min(2, $tag.Length - $k)); W "$Acc$cur$Txt`b"; Start-Sleep -Milliseconds 12 }
    for ($k = 0; $k -lt 3; $k++) { W " `b"; Start-Sleep -Milliseconds 110; W "$Acc$cur$R`b"; Start-Sleep -Milliseconds 110 }
    W " "
    WL $R
    WL "    ${Dim}installer $($G.Dot) open source $($G.Dot) github.com/trbrnt/Veil$R"
    WL ""
    # A lime-to-teal rule that draws itself.
    W "    "; $n = 44
    for ($k = 0; $k -lt $n; $k++) { W ((RgbA (Mix $cLime $cTeal ($k / ($n - 1)))) + $G.Heavy); if ($k % 4 -eq 3) { Start-Sleep -Milliseconds 8 } }
    WL $R; WL ""
    ShowCursor
}

# While the first menu waits, a light sweeps across the logo every few seconds. It's drawn in place at the
# top of the screen, so only while nothing has scrolled.
$Script:Idle = $null; $Script:Tick = 0
function Living-Logo {
    $Script:Tick++
    $t = $Script:Tick % 110
    if ($t -gt 24) { return }
    try {
        if ([Console]::WindowTop -ne 0 -or [Console]::CursorTop -ge [Console]::WindowHeight - 1) { return }
        W "${E}7$E[2;1H"
        Logo-Frame $(if ($t -eq 24) { -100 } else { -8 + $t * 2.3 })
        W "${E}8"
    } catch {}
}

# Section headers: the step number in a solid lime chip, then the title.
$Script:Steps = 4
function Section([int]$n, [string]$title) {
    $chip = "$E[48;2;217;255;107m$E[38;2;16;18;22m$B $n $R"
    $tail = [string]$G.Line * [Math]::Max(3, 46 - $title.Length)
    WL "  $Faint$($G.Bar)$R"
    WL "  $Faint$([char]0x251C)$($G.Line)$R $chip  $B$(Grad $title $cWhite @(185, 191, 205))  $Faint$tail $Dim$n/$($Script:Steps)$R"
    WL "  $Faint$($G.Bar)$R"
}

# ---- Questions ----

function Select-One($question, [string[]]$options, [int]$selected = 0) {
    HideCursor
    $draw = {
        WL "  $Acc$($G.Active)$R  $B$Txt$question$R"
        for ($i = 0; $i -lt $options.Count; $i++) {
            if ($i -eq $selected) { WL "  $Acc$($G.Bar)$R  $Acc$($G.On)$R $Txt$($options[$i])$R" }
            else { WL "  $Acc$($G.Bar)$R  $Faint$($G.Off) $Dim$($options[$i])$R" }
        }
        WL "  $Acc$($G.End)$R  ${Faint}use the arrow keys and Enter$R"
    }
    & $draw
    while ($true) {
        if ($Script:Idle) { while (-not [Console]::KeyAvailable) { & $Script:Idle; Start-Sleep -Milliseconds 40 } }
        $k = [Console]::ReadKey($true)
        if ($k.Key -eq "Enter") { break }
        if ($k.Key -in "UpArrow", "LeftArrow") { $selected = ($selected - 1 + $options.Count) % $options.Count }
        elseif ($k.Key -in "DownArrow", "RightArrow", "Tab") { $selected = ($selected + 1) % $options.Count }
        elseif ("$($k.KeyChar)" -match "^[1-9]$" -and [int]"$($k.KeyChar)" -le $options.Count) { $selected = [int]"$($k.KeyChar)" - 1; break }
        else { continue }
        Up ($options.Count + 2); & $draw
    }
    Up ($options.Count + 2)
    WL "  $Green$($G.Done)$R  $Txt$question$R"
    WL "  $Faint$($G.Bar)$R  $Dim$($options[$selected])$R"
    ShowCursor
    return $selected
}

function Confirm($question, [bool]$default = $true) {
    HideCursor
    $yes = $default
    $draw = {
        $y = if ($yes) { "$Acc$($G.On)$R ${Txt}Yes$R" } else { "$Faint$($G.Off) ${Dim}Yes$R" }
        $n = if (-not $yes) { "$Acc$($G.On)$R ${Txt}No$R" } else { "$Faint$($G.Off) ${Dim}No$R" }
        WL "  $Acc$($G.Active)$R  $B$Txt$question$R"
        WL "  $Acc$($G.Bar)$R  $y  $Faint/$R  $n"
        WL "  $Acc$($G.End)$R"
    }
    & $draw
    while ($true) {
        $k = [Console]::ReadKey($true)
        if ($k.Key -eq "Enter") { break }
        if ($k.Key -eq "Y") { $yes = $true; break }
        if ($k.Key -eq "N") { $yes = $false; break }
        if ($k.Key -in "LeftArrow", "RightArrow", "UpArrow", "DownArrow", "Tab") { $yes = -not $yes; Up 3; & $draw }
    }
    Up 3
    WL "  $Green$($G.Done)$R  $Txt$question$R"
    WL "  $Faint$($G.Bar)$R  $Dim$(if ($yes) { 'Yes' } else { 'No' })$R"
    ShowCursor
    return $yes
}

function Ask($question, $hint = "") {
    WL "  $Acc$($G.Active)$R  $B$Txt$question$R"
    if ($hint) { WL "  $Acc$($G.Bar)$R  $Faint$hint$R" }
    W "  $Acc$($G.Bar)$R  $Acc$($G.Arrow)$R $Txt"
    $a = [Console]::ReadLine()
    W $R
    Up ($(if ($hint) { 3 } else { 2 }))
    $a = "$a".Trim()
    WL "  $Green$($G.Done)$R  $Txt$question$R"
    WL "  $Faint$($G.Bar)$R  $Dim$(if ($a) { $a } else { '(empty)' })$R"
    return $a
}

# Six boxes that fill in as the code is typed; it continues by itself after the last digit.
function Ask-Code($question, [int]$len = 6) {
    HideCursor
    $digits = ""
    $draw = {
        WL "  $Acc$($G.Active)$R  $B$Txt$question$R"
        $top = ""; $mid = ""; $bot = ""
        for ($k = 0; $k -lt $len; $k++) {
            $c = if ($k -eq $digits.Length) { $Acc } elseif ($k -lt $digits.Length) { RgbA $cTeal } else { $Faint }
            $inner = if ($k -lt $digits.Length) { "$B$(RgbA $cWhite)$($digits[$k])$R" } elseif ($k -eq $digits.Length) { "${Acc}_$R" } else { " " }
            $top += "$c$($G.TL)$($G.Line)$($G.Line)$($G.Line)$($G.TR)$R "
            $mid += "$c$($G.V)$R $inner $c$($G.V)$R "
            $bot += "$c$($G.BL)$($G.Line)$($G.Line)$($G.Line)$($G.BR)$R "
            if ($k -eq 2) { $top += "  "; $mid += "  "; $bot += "  " }
        }
        WL "  $Acc$($G.Bar)$R  $top"
        WL "  $Acc$($G.Bar)$R  $mid"
        WL "  $Acc$($G.Bar)$R  $bot"
        WL "  $Acc$($G.End)$R  ${Faint}type the code shown on the TV$R"
    }
    & $draw
    while ($digits.Length -lt $len) {
        $k = [Console]::ReadKey($true)
        if ("$($k.KeyChar)" -match "^[0-9]$") { $digits += $k.KeyChar }
        elseif ($k.Key -eq "Backspace" -and $digits.Length -gt 0) { $digits = $digits.Substring(0, $digits.Length - 1) }
        else { continue }
        Up 5; & $draw
    }
    Start-Sleep -Milliseconds 260
    Up 5
    WL "  $Green$($G.Done)$R  $Txt$question$R"
    WL "  $Faint$($G.Bar)$R  $Dim$($digits.Substring(0, 3)) $($digits.Substring(3))$R"
    ShowCursor
    return $digits
}

function Pause-Until($text) {
    WL "  $Acc$($G.Active)$R  $B$Txt$text$R"
    WL "  $Acc$($G.End)$R  ${Faint}press Enter when the TV shows the code$R"
    HideCursor; while ([Console]::ReadKey($true).Key -ne "Enter") {}; ShowCursor
    Up 2
    WL "  $Green$($G.Done)$R  $Txt$text$R"
}

# ---- Waiting ----

$Script:Frame = 0
# A comet streaking along a short track.
function SpinDots {
    $n = 10; $head = ($Script:Frame % ($n + 6)) - 1
    $s = ""
    for ($q = 0; $q -lt $n; $q++) {
        $d = $head - $q
        $s += if ($d -eq 0) { (RgbA $cWhite) + $G.Heavy } elseif ($d -gt 0 -and $d -lt 6) { (RgbA (Mix $cLime @(40, 46, 56) ($d / 6))) + $G.Heavy } else { "$Faint$($G.Line)" }
    }
    $s + $R
}
# The label with a light sweeping through it.
function Shimmer([string]$text) {
    $pos = ($Script:Frame % ($text.Length + 14)) - 5
    $sb = New-Object Text.StringBuilder
    for ($k = 0; $k -lt $text.Length; $k++) {
        $d = [Math]::Abs($k - $pos)
        [void]$sb.Append((RgbA (Mix $cSilver $cWhite $(if ($d -lt 5) { 1 - $d / 5 } else { 0 })))).Append($text[$k])
    }
    $sb.Append($R).ToString()
}
function SpinFrame($text) {
    $Script:Frame++
    W "`r$E[2K  $(SpinDots) $(Shimmer $text)"
}
function SpinClear { W "`r$E[2K" }

# Runs adb and returns everything it printed as text (never as a PowerShell error), with a spinner.
function Run-Adb([string[]]$a, [string]$label = "") {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $AdbExe
    $psi.Arguments = ($a | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join " "
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $p = [Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEndAsync(); $err = $p.StandardError.ReadToEndAsync()
    if ($label) { HideCursor; while (-not $p.HasExited) { SpinFrame $label; Start-Sleep -Milliseconds 120 }; SpinClear; ShowCursor }
    $p.WaitForExit()
    return ($out.Result + $err.Result).Trim()
}
function Sh([string]$cmd) { Run-Adb @("-s", $Script:Serial, "shell", $cmd) }

function Download($url, $file, $label) {
    $req = [Net.HttpWebRequest]::Create($url); $req.UserAgent = "Veil-installer"
    $res = $req.GetResponse(); $total = $res.ContentLength
    $in = $res.GetResponseStream(); $fs = [IO.File]::Create($file)
    $buf = New-Object byte[] 65536; $done = 0L; $last = [DateTime]::MinValue
    HideCursor
    try {
        while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
            $fs.Write($buf, 0, $n); $done += $n
            if (([DateTime]::Now - $last).TotalMilliseconds -gt 80) {
                $last = [DateTime]::Now
                $w = 28
                $f = if ($total -gt 0) { [Math]::Min(1, $done / $total) } else { 0 }
                $fill = [int]($f * $w)
                $bar = "$Acc" + ([string]$G.Heavy * $fill) + "$Faint" + ([string]$G.Line * ($w - $fill)) + $R
                $mb = "{0:N1} / {1:N1} MB" -f ($done / 1MB), ($total / 1MB)
                $Script:Frame++
                $bar = ""
                for ($q = 0; $q -lt $w; $q++) { $bar += if ($q -lt $fill) { (RgbA (Mix $cLime $cTeal ($q / ($w - 1)))) + $G.Heavy } else { "$Faint$($G.Line)" } }
                W "`r$E[2K  $(Shimmer $label)  $bar$R  $Txt$([int]($f * 100))%$R  $Dim$mb$R"
            }
        }
    } finally { $fs.Close(); $in.Close(); $res.Close(); SpinClear; ShowCursor }
}

# Confetti bursting out from the middle, then gone.
function Burst {
    $rows = 8; $cols = 58
    $colors = @($cLime, $cTeal, $cWhite, @(255, 200, 96), @(190, 160, 255))
    $glyphs = @("*", "+", [string][char]0x00B7, [string][char]0x2022, [string][char]0x00B0)
    $parts = for ($i = 0; $i -lt 80; $i++) {
        $a = $Rng.NextDouble() * 2 * [Math]::PI; $sp = 0.5 + $Rng.NextDouble() * 1.5
        @{ x = $cols / 2.0; y = $rows / 2.0; vx = [Math]::Cos($a) * $sp * 2.4; vy = [Math]::Sin($a) * $sp * 0.8 - 0.5
           c = $colors[$Rng.Next($colors.Count)]; g = $glyphs[$Rng.Next($glyphs.Count)] }
    }
    HideCursor
    for ($r = 0; $r -lt $rows; $r++) { WL "" }
    $frames = 22
    for ($f = 0; $f -lt $frames; $f++) {
        $grid = New-Object 'string[,]' $rows, $cols
        foreach ($p in $parts) {
            $p.x += $p.vx; $p.y += $p.vy; $p.vy += 0.09; $p.vx *= 0.93
            $xi = [int]$p.x; $yi = [int]$p.y
            if ($xi -ge 0 -and $xi -lt $cols -and $yi -ge 0 -and $yi -lt $rows) { $grid[$yi, $xi] = (RgbA (Mix $p.c @(40, 46, 56) ($f / $frames))) + $p.g }
        }
        $sb = New-Object Text.StringBuilder
        [void]$sb.Append("$E[${rows}A")
        for ($r = 0; $r -lt $rows; $r++) {
            [void]$sb.Append("`r$E[2K     ")
            for ($c = 0; $c -lt $cols; $c++) { [void]$sb.Append($(if ($grid[$r, $c]) { $grid[$r, $c] } else { " " })) }
            [void]$sb.Append("$R`n")
        }
        W $sb.ToString(); Start-Sleep -Milliseconds 30
    }
    Up $rows
    ShowCursor
}

# A box with a lime-to-teal frame. Lines starting with "*" are headings (bold, gradient).
function Card([string[]]$lines) {
    $shown = $lines | ForEach-Object { if ($_.StartsWith("*")) { $_.Substring(1) } else { $_ } }
    $w = ($shown | Measure-Object -Property Length -Maximum).Maximum + 6
    HideCursor
    WL "     $(Grad ("$($G.TL)" + ([string]$G.Line * $w) + "$($G.TR)") $cLime $cTeal)"
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $t = $shown[$i]; $pad = " " * ($w - 3 - $t.Length)
        $body = if ($lines[$i].StartsWith("*")) { "$B$(Grad $t $cLime $cTeal)" } else { "$Txt$t$R" }
        WL "     $(RgbA $cLime)$($G.V)$R   $body$pad$(RgbA $cTeal)$($G.V)$R"
        Start-Sleep -Milliseconds 30
    }
    WL "     $(Grad ("$($G.BL)" + ([string]$G.Line * $w) + "$($G.BR)") $cLime $cTeal)"
    ShowCursor
}
function Elapsed {
    $t = (Get-Date) - $Script:Started
    if ($t.TotalMinutes -ge 1) { "{0} min {1} s" -f [int][Math]::Floor($t.TotalMinutes), $t.Seconds } else { "{0} s" -f [int]$t.TotalSeconds }
}

# ==== The TV =========================================================================================

# A small card about the TV that was found, with a glowing TV icon.
function Device-Card($model, $release) {
    $name = Sh "settings get global device_name"
    if (-not $name -or $name -eq "null" -or $name -eq $model) { $name = $model; $sub = "" } else { $sub = $model }
    $size = ""; if ((Sh "wm size") -match "(\d+)x(\d+)") { $size = "$($Matches[1])$([char]0xD7)$($Matches[2])" }
    $screen = ""; for ($q = 0; $q -lt 9; $q++) { $screen += (RgbA (Mix $cLime $cTeal ($q / 8))) + [char]0x2588 }
    $icon = @(
        "$Faint$($G.TL)$([string]$G.Line * 11)$($G.TR)$R",
        "$Faint$($G.V)$R $screen$R $Faint$($G.V)$R",
        "$Faint$($G.V)$R $screen$R $Faint$($G.V)$R",
        "$Faint$($G.BL)$([string]$G.Line * 4)$([char]0x252C)$($G.Line)$([char]0x252C)$([string]$G.Line * 4)$($G.BR)$R",
        "    $Faint$([string][char]0x2550 * 5)$R   "
    )
    $info = @(
        "$B$Txt$name$R",
        $(if ($sub) { "$Dim$sub$R" } else { "" }),
        "${Txt}Android $release$R" + $(if ($size) { "  $Faint$($G.Dot)$R  $Txt$size$R" } else { "" }),
        "${Green}$($G.On)$R ${Dim}connected over Wi-Fi$R",
        ""
    )
    for ($i = 0; $i -lt 5; $i++) { WL "  $Faint$($G.Bar)$R    $($icon[$i])   $($info[$i])"; Start-Sleep -Milliseconds 25 }
}

# A live look at the TV: a screenshot drawn as colour pixel art (two pixels per character, using half blocks).
function Peek-Tv {
    try {
        Add-Type -AssemblyName System.Drawing
        HideCursor
        for ($i = 0; $i -lt 22; $i++) { SpinFrame "Waiting for Veil to open"; Start-Sleep -Milliseconds 120 }
        SpinClear; ShowCursor
        $remote = "/data/local/tmp/veil-peek.png"; $file = "$Dir\peek.png"
        Run-Adb @("-s", $Script:Serial, "shell", "screencap -p $remote") "Taking a peek at your TV" | Out-Null
        Run-Adb @("-s", $Script:Serial, "pull", $remote, $file) "Taking a peek at your TV" | Out-Null
        Sh "rm $remote" | Out-Null
        if (-not (Test-Path $file)) { return }
        $img = [Drawing.Image]::FromFile($file)
        $cols = 64; $px = [int]([Math]::Round($cols * $img.Height / $img.Width / 2) * 2)
        $bmp = New-Object Drawing.Bitmap $cols, $px
        $g = [Drawing.Graphics]::FromImage($bmp)
        $g.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.DrawImage($img, 0, 0, $cols, $px)
        $g.Dispose(); $img.Dispose(); Remove-Item $file -ErrorAction SilentlyContinue
        $half = [char]0x2580
        WL "  $Faint$($G.Bar)$R"
        WL "  $Faint$($G.Bar)$R  $(Grad "Live from your TV" $cLime $cTeal)"
        WL "  $Faint$($G.Bar)$R  $(Grad ("$($G.TL)" + ([string]$G.Line * $cols) + "$($G.TR)") $cLime $cTeal)"
        HideCursor
        for ($y = 0; $y -lt $px; $y += 2) {
            $sb = New-Object Text.StringBuilder
            [void]$sb.Append("  $Faint$($G.Bar)$R  $(RgbA $cLime)$($G.V)")
            for ($x = 0; $x -lt $cols; $x++) {
                $a = $bmp.GetPixel($x, $y); $b = $bmp.GetPixel($x, $y + 1)
                [void]$sb.Append("$E[38;2;$($a.R);$($a.G);$($a.B)m$E[48;2;$($b.R);$($b.G);$($b.B)m$half")
            }
            [void]$sb.Append("$R$(RgbA $cTeal)$($G.V)$R")
            WL $sb.ToString(); Start-Sleep -Milliseconds 18
        }
        WL "  $Faint$($G.Bar)$R  $(Grad ("$($G.BL)" + ([string]$G.Line * $cols) + "$($G.BR)") $cLime $cTeal)"
        ShowCursor
        $bmp.Dispose()
    } catch { SpinClear; ShowCursor }
}

function Get-Adb {
    if (Test-Path $AdbExe) { Done "Google's adb tool is ready"; return }
    New-Item -ItemType Directory -Force $Dir | Out-Null
    $zip = "$Dir\platform-tools.zip"
    Download "https://dl.google.com/android/repository/platform-tools-latest-windows.zip" $zip "Getting Google's adb tool"
    Expand-Archive $zip -DestinationPath $Dir -Force
    Remove-Item $zip
    Done "Downloaded Google's adb tool"
}

function Find-Mdns($type) {
    foreach ($l in ((Run-Adb @("mdns", "services")) -split "`n")) { if ($l -match "$type\S*\s+([0-9.]+:[0-9]+)") { return $Matches[1] } }
    return $null
}

function Wait-Authorized($target) {
    Info "If the TV asks 'Allow debugging?', tick 'Always allow' and choose Allow."
    HideCursor
    try {
        for ($i = 0; $i -lt 300; $i++) {
            if ($i % 8 -eq 0) { if ((Run-Adb @("-s", $target, "get-state")) -match "^device") { return $true } }
            SpinFrame "Waiting for the TV to allow this computer"
            Start-Sleep -Milliseconds 150
        }
    } finally { SpinClear; ShowCursor }
    return $false
}

function Connect-Tv {
    Info "On the TV, open Settings > Developer options (often under System or Device Preferences)."
    Info "Not there? Settings > System > About, then click 'Build' 7 times."
    Rail
    $wireless = (Select-One "What does Developer options have?" @("Wireless debugging (with a pairing code)", "USB debugging, Network debugging or ADB debugging")) -eq 0
    Rail
    if ($wireless) {
        Pause-Until "On the TV: Wireless debugging > On > Pair device with pairing code"
        Run-Adb @("start-server") "Starting adb" | Out-Null
        $pair = $null
        HideCursor
        for ($i = 0; $i -lt 40 -and -not $pair; $i++) {
            if ($i % 5 -eq 0) { $pair = Find-Mdns "tls-pairing" }
            if (-not $pair) { SpinFrame "Looking for the TV on your network"; Start-Sleep -Milliseconds 150 }
        }
        SpinClear; ShowCursor
        if ($pair) { Done "Found the TV at $pair" }
        else { $pair = Ask "The IP address and port shown under the pairing code" "like 192.168.x.x:37123" }
        Rail
        $code = Ask-Code "The pairing code"
        $out = Run-Adb @("pair", $pair, $code) "Pairing"
        if ($out -notmatch "Successfully paired") { Fail "Pairing didn't work ($out). Run the installer again and check the code." }
        Done "Paired with the TV"
        $ip = $pair.Split(":")[0]
        $target = $null
        HideCursor
        for ($i = 0; $i -lt 60 -and -not $target; $i++) {
            if ($i % 5 -eq 0) { $f = Find-Mdns "tls-connect"; if ($f -and $f.StartsWith("${ip}:")) { $target = $f } }
            if (-not $target) { SpinFrame "Connecting"; Start-Sleep -Milliseconds 150 }
        }
        SpinClear; ShowCursor
        if (-not $target) {
            Rail
            $target = Ask "The IP address and port at the top of the Wireless debugging screen" "like ${ip}:41234"
        }
    } else {
        Info "Turn on USB debugging (or Network / ADB debugging). The TV's IP address is under Settings > Network."
        Rail
        $ip = Ask "The TV's IP address" "like 192.168.x.x"
        $target = "${ip}:5555"
    }
    $out = Run-Adb @("connect", $target) "Connecting to $target"
    if ($out -notmatch "connected") { Fail "Couldn't connect to $target ($out). Is this computer on the same network as the TV?" }
    if (-not (Wait-Authorized $target)) { Fail "The TV didn't allow the connection. Run the installer again and choose Allow on the TV." }
    $Script:Serial = $target
    $model = Sh "getprop ro.product.model"
    $Script:Model = $model
    $sdk = [int](Sh "getprop ro.build.version.sdk")
    $release = Sh "getprop ro.build.version.release"
    Done "Connected"
    Device-Card $model $release
    if ($sdk -lt 28) { Fail "Veil needs Android 9 or newer; this TV has Android $release." }
    return $sdk
}

# ---- Backups ----

function TvId { Sh "settings get secure android_id" }

# The TV's own launcher (skipping Veil, setup/recovery screens and the fallback), for backups taken while an
# older Veil is already installed: "original settings" must never point back at Veil.
function Get-StockHome {
    (Sh "cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.HOME") -split "`n" |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -match '^[\w.]+/[\w.$]+$' -and $_ -notmatch [regex]::Escape($Pkg) -and $_ -notmatch '(?i)setup|recovery|fallback' } |
        Select-Object -First 1
}

function Backup-Tv($sdk) {
    $file = "$Dir\tv-backup-$(TvId).txt"
    if (Test-Path $file) { Done "The TV's original settings are saved (from an earlier run)"; return }
    $homeRole = if ($sdk -ge 29) { Sh "cmd role get-role-holders --user 0 android.app.role.HOME" } else { "" }
    $resolved = ((Sh "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME") -split "`n" | Select-Object -Last 1).Trim()
    $saver = Sh "settings get secure screensaver_components"
    $a11yList = Sh "settings get secure enabled_accessibility_services"
    $a11yOn = Sh "settings get secure accessibility_enabled"
    $dnsMode = Sh "settings get global private_dns_mode"
    $dnsHost = Sh "settings get global private_dns_specifier"
    # An older Veil is already set up: record the TV's own values instead of Veil's.
    $stock = Get-StockHome
    if ($homeRole -match [regex]::Escape($Pkg) -and $stock) { $homeRole = $stock.Split("/")[0] }
    if ($resolved -match [regex]::Escape($Pkg) -and $stock) { $resolved = $stock }
    if ($saver -match [regex]::Escape($Pkg)) { $saver = "null" }
    $a11yList = ($a11yList -split ":" | Where-Object { $_ -and $_ -ne "null" -and $_ -ne $A11y }) -join ":"
    if (-not $a11yList) { $a11yList = "null"; $a11yOn = "0" }
    if ((Sh "pm list packages $Pkg") -match "package:" -and $dnsMode -eq "hostname" -and $dnsHost -match "adguard-dns|nextdns") {
        $dnsMode = "opportunistic"; $dnsHost = "null"   # Veil's own ad blocking was on
    }
    $lines = @(
        "model=$(Sh 'getprop ro.product.model')", "home_role=$homeRole", "home_activity=$resolved",
        "screensaver_components=$saver", "enabled_accessibility_services=$a11yList", "accessibility_enabled=$a11yOn",
        "private_dns_mode=$dnsMode", "private_dns_specifier=$dnsHost"
    )
    New-Item -ItemType Directory -Force $Dir | Out-Null
    [IO.File]::WriteAllLines($file, $lines)
    Done "Saved the TV's current settings, so everything can be undone"
}

function Read-Backup {
    $file = "$Dir\tv-backup-$(TvId).txt"
    if (-not (Test-Path $file)) { return $null }
    $b = @{}
    foreach ($l in [IO.File]::ReadAllLines($file)) { $i = $l.IndexOf("="); if ($i -gt 0) { $b[$l.Substring(0, $i)] = $l.Substring($i + 1) } }
    return $b
}

function Export-VeilSettings {
    $r = Sh "am broadcast -f 0x20 -n $Pkg/.SettingsTransfer -a $Pkg.EXPORT_SETTINGS"
    if ($r -notmatch "result=1") { return $null }
    $json = Sh "cat /sdcard/Android/data/$Pkg/files/veil-settings.json"
    Sh "rm /sdcard/Android/data/$Pkg/files/veil-settings.json" | Out-Null
    if ($json -notmatch "veilSettings") { return $null }
    $file = "$Dir\veil-settings-$(TvId).json"
    [IO.File]::WriteAllText($file, $json)
    return $file
}

function Import-VeilSettings($file) {
    $b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($file))
    (Sh "am broadcast -f 0x20 -n $Pkg/.SettingsTransfer -a $Pkg.IMPORT_SETTINGS --es b64 $b64") -match "result=1"
}

# ---- Install / remove ----

function Get-Release {
    $url = if ($env:VEIL_VERSION) { "https://api.github.com/repos/$Repo/releases/tags/v$($env:VEIL_VERSION)" }
           else { "https://api.github.com/repos/$Repo/releases/latest" }
    $rel = Invoke-RestMethod $url -Headers @{ "User-Agent" = "Veil-installer"; "Accept" = "application/vnd.github+json" }
    $asset = $rel.assets | Where-Object { $_.name -like "*.apk" } | Select-Object -First 1
    if (-not $asset) { Fail "The release has no APK file." }
    return @{ Version = $rel.tag_name; Url = $asset.browser_download_url; Sha = ("$($asset.digest)" -replace "^sha256:", ""); Name = $asset.name }
}

function Install-Veil($sdk) {
    Section 3 "Install"
    if ($env:VEIL_APK) {
        if (-not (Test-Path $env:VEIL_APK)) { Fail "VEIL_APK points to a file that doesn't exist: $($env:VEIL_APK)" }
        $apk = $env:VEIL_APK
        $ver = "test build"
        Warn "Installing a local test file instead of the GitHub release"
    } else {
        $rel = Get-Release
        $apk = "$Dir\$($rel.Name)"; $ver = $rel.Version
        Download $rel.Url $apk "Downloading Veil $ver"
        if ($rel.Sha -and ((Get-FileHash $apk -Algorithm SHA256).Hash.ToLower() -ne $rel.Sha.ToLower())) {
            Remove-Item $apk; Fail "The download was damaged (checksum mismatch). Run the installer again."
        }
        Done "Downloaded Veil $ver $($G.Dot) checksum verified"
    }
    Backup-Tv $sdk
    $installed = (Sh "pm list packages $Pkg") -match "(?m)^package:$([regex]::Escape($Pkg))\s*$"
    Rail
    if (-not (Confirm $(if ($installed) { "Update Veil on the TV to ${ver}?" } else { "Install Veil $ver on the TV?" }))) { Fail "Stopped. Nothing was installed." }

    $out = Run-Adb @("-s", $Script:Serial, "install", "-r", $apk) "Installing Veil"
    if ($out -match "INSTALL_FAILED_UPDATE_INCOMPATIBLE|signatures do not match") {
        Rail
        Warn "This TV has a Veil that was built on another computer. It has to be replaced."
        $settings = Export-VeilSettings
        if ($settings) { Done "Saved its settings (sign-ins and API keys stay private: you reconnect them on your phone)" }
        else { Info "That Veil is too old to save its settings; you'll pick them again on your phone." }
        Rail
        if (-not (Confirm "Replace it with the official Veil?")) { Fail "Stopped. The old Veil is still installed." }
        Run-Adb @("-s", $Script:Serial, "uninstall", $Pkg) "Removing the old Veil" | Out-Null
        $out = Run-Adb @("-s", $Script:Serial, "install", $apk) "Installing Veil"
        if ($out -notmatch "Success") { Fail "Installing failed: $out" }
        if ($settings -and (Import-VeilSettings $settings)) { Done "Settings restored" }
    } elseif ($out -match "INSTALL_FAILED_VERSION_DOWNGRADE") {
        Done "This TV already has a newer Veil"
    } elseif ($out -notmatch "Success") {
        Fail "Installing failed: $out"
    }
    Done "Veil is installed"

    Section 4 "Set up"
    HideCursor; SpinFrame "Setting things up"
    Sh "pm grant $Pkg android.permission.WRITE_SECURE_SETTINGS" | Out-Null
    Sh "pm grant $Pkg android.permission.RECORD_AUDIO" | Out-Null
    Sh "appops set $Pkg REQUEST_INSTALL_PACKAGES allow" | Out-Null
    Sh "cmd notification allow_listener $Pkg/$Pkg.MediaListener" | Out-Null
    SpinClear; ShowCursor
    Done "Permissions $($G.Dot) ad blocking, visualizer, now playing, updates"
    $list = Sh "settings get secure enabled_accessibility_services"
    if ($list -notmatch [regex]::Escape($A11y)) {
        $new = if ($list -eq "" -or $list -eq "null") { $A11y } else { "${list}:$A11y" }
        Sh "settings put secure enabled_accessibility_services $new" | Out-Null
    }
    Sh "settings put secure accessibility_enabled 1" | Out-Null
    Done "Home button helper"
    if ($sdk -ge 29) { Sh "cmd role add-role-holder --user 0 android.app.role.HOME $Pkg" | Out-Null }
    Sh "cmd package set-home-activity --user 0 $Pkg/.MainActivity" | Out-Null
    Sh "settings put secure screensaver_components $Pkg/$Pkg.VeilDream" | Out-Null
    Done "Home screen and screensaver"
    if ((Sh "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME") -notmatch [regex]::Escape($Pkg)) {
        Info "This TV opens its own home screen first; Veil takes over when you press Home (a short flash is normal)."
    }
    Sh "am start -a android.intent.action.MAIN -c android.intent.category.HOME" | Out-Null
    $took = Elapsed
    Peek-Tv
    Rail
    WL "  $Acc$($G.End)$R  $B${Txt}Veil is ready$R  ${Dim}in $took$R"
    WL ""
    Chime
    Burst
    Card @(
        "*Veil is ready",
        "Installed on your $($Script:Model) in $took.",
        "",
        "Look at your TV: scan the code on the screen",
        "with your phone to finish setting Veil up.",
        "",
        "Veil updates itself from now on. To remove it,",
        "run this installer again and choose Remove."
    )
    WL ""
}

function Remove-Veil($sdk) {
    $b = Read-Backup
    Section 3 "Restore"
    if (-not $b) { Warn "No saved settings for this TV on this computer; Android will use its defaults." }
    if (-not (Confirm "Remove Veil and restore the TV's original settings?" $false)) { Fail "Stopped. Nothing was changed." }
    HideCursor; SpinFrame "Restoring the TV"
    if ($b -and $b.home_role -and $sdk -ge 29) { Sh "cmd role add-role-holder --user 0 android.app.role.HOME $($b.home_role)" | Out-Null }
    if ($b -and $b.home_activity -match "/") { Sh "cmd package set-home-activity --user 0 $($b.home_activity)" | Out-Null }
    if ($b) {
        if ($b.screensaver_components -and $b.screensaver_components -ne "null") { Sh "settings put secure screensaver_components $($b.screensaver_components)" | Out-Null }
        else { Sh "settings delete secure screensaver_components" | Out-Null }
        foreach ($k in "private_dns_mode", "private_dns_specifier") {
            if ($b[$k] -and $b[$k] -ne "null") { Sh "settings put global $k $($b[$k])" | Out-Null } else { Sh "settings delete global $k" | Out-Null }
        }
    }
    $left = ((Sh "settings get secure enabled_accessibility_services") -split ":" | Where-Object { $_ -and $_ -ne "null" -and $_ -ne $A11y }) -join ":"
    if ($left) { Sh "settings put secure enabled_accessibility_services $left" | Out-Null }
    else { Sh "settings delete secure enabled_accessibility_services" | Out-Null; Sh "settings put secure accessibility_enabled 0" | Out-Null }
    Sh "cmd notification disallow_listener $Pkg/$Pkg.MediaListener" | Out-Null
    SpinClear; ShowCursor
    Run-Adb @("-s", $Script:Serial, "uninstall", $Pkg) "Removing Veil" | Out-Null
    Sh "am start -a android.intent.action.MAIN -c android.intent.category.HOME" | Out-Null
    Done "Veil is removed and the TV's settings are back"
    WL "  $Acc$($G.End)$R  ${Txt}All done$R"
    WL ""
}

# ==== Main ===========================================================================================

try {
    $Script:Started = Get-Date
    try { $Host.UI.RawUI.WindowTitle = "Veil installer" } catch {}
    try { Clear-Host } catch {}
    W "$E[2J$E[3J$E[H"
    Logo
    WL "  $Faint$($G.Top)$R  $B${Txt}veil installer$R"
    Rail
    $Script:Idle = { Living-Logo }
    $choice = Select-One "What would you like to do?" @("Install or update Veil", "Remove Veil and restore the TV")
    $Script:Idle = $null; $Script:Tick = 23; Living-Logo   # leave it clean
    $Script:Steps = if ($choice -eq 0) { 4 } else { 3 }
    Section 1 "Prepare"
    Get-Adb
    Section 2 "Connect to your TV"
    $sdk = Connect-Tv
    if ($choice -eq 0) { Install-Veil $sdk } else { Remove-Veil $sdk }
} catch {
    if ("$_" -ne "stop") { WL ""; WL "  $Red$($G.Fail)$R  ${Red}Something went wrong: $_$R"; WL "" }
} finally {
    ShowCursor; W $R
    if (Test-Path $AdbExe) { Run-Adb @("kill-server") | Out-Null }
}
