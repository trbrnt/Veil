# Veil installer for Windows. Open source: https://github.com/trbrnt/Veil
#
# Run it from PowerShell (no admin needed):
#     irm https://trbrnt.github.io/Veil/install.ps1 | iex
#
# It connects to your TV over Wi-Fi (Android's wireless or network debugging), installs the latest official
# Veil release from GitHub, and sets it up. It asks before every change on the TV, saves the TV's own
# settings first so everything can be undone, and offers "Remove Veil" in the same menu.
# Nothing is installed on this computer except a folder with Google's adb tool and your backups:
#     %LOCALAPPDATA%\Veil-installer
#
# For testing a specific release: $env:VEIL_VERSION = "3.0.0" before running it.

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Repo = "trbrnt/Veil"
$Pkg = "dev.veil.launcher"
$Home_ = "$env:LOCALAPPDATA\Veil-installer"
$Adb = "$Home_\platform-tools\adb.exe"
$A11y = "$Pkg/$Pkg.HomeButtonService"
$Script:Serial = $null

function Say($text, $color = "Gray") { Write-Host $text -ForegroundColor $color }
function Step($text) { Write-Host ""; Write-Host "  $text" -ForegroundColor Cyan }
function Ok($text) { Write-Host "  [ok] $text" -ForegroundColor Green }
function Warn($text) { Write-Host "  [!] $text" -ForegroundColor Yellow }
function Fail($text) { Write-Host ""; Write-Host "  [x] $text" -ForegroundColor Red; throw "stop" }
function Ask($q) { (Read-Host "  $q").Trim() }
function YesNo($q, $default = $true) {
    $hint = if ($default) { "Y/n" } else { "y/N" }
    $a = Ask "$q [$hint]"
    if ($a -eq "") { return $default }
    return $a -match "^(y|yes|j|ja)$"
}

# ---- adb ---------------------------------------------------------------------------------------

function Adb { & $Adb @args 2>&1 | ForEach-Object { "$_" } }
function Sh($cmd) { (Adb -s $Script:Serial shell $cmd) -join "`n" }

function Get-Adb {
    if (Test-Path $Adb) { return }
    Step "Downloading Google's Android platform tools (adb, about 7 MB)..."
    New-Item -ItemType Directory -Force $Home_ | Out-Null
    $zip = "$Home_\platform-tools.zip"
    Invoke-WebRequest "https://dl.google.com/android/repository/platform-tools-latest-windows.zip" -OutFile $zip -UseBasicParsing
    Expand-Archive $zip -DestinationPath $Home_ -Force
    Remove-Item $zip
    Ok "adb is ready (in $Home_)"
}

function Find-Mdns($type) {
    $lines = Adb mdns services
    foreach ($l in $lines) { if ($l -match "$type\S*\s+([0-9.]+:[0-9]+)") { return $Matches[1] } }
    return $null
}

function Wait-Authorized($target) {
    Say "  Look at the TV: if it asks 'Allow debugging?', tick 'Always allow' and choose Allow."
    for ($i = 0; $i -lt 60; $i++) {
        $state = (Adb -s $target get-state) -join ""
        if ($state -match "^device") { return $true }
        Start-Sleep 2
    }
    return $false
}

function Connect-Tv {
    Step "Connecting to the TV"
    Say "  On the TV, open Settings and find Developer options (often under System or Device Preferences)."
    Say "  If you don't see it: Settings > System > About, then click 'Build' (or 'Android TV OS build') 7 times."
    Say ""
    $wireless = YesNo "Does Developer options have 'Wireless debugging'?"
    if ($wireless) {
        Say ""
        Say "  On the TV: Wireless debugging > turn it on > 'Pair device with pairing code'. Keep that screen open."
        Ask "Press Enter when the TV shows a pairing code" | Out-Null
        Adb start-server | Out-Null
        $pair = $null
        for ($i = 0; $i -lt 8 -and -not $pair; $i++) { $pair = Find-Mdns "tls-pairing"; if (-not $pair) { Start-Sleep 1 } }
        if ($pair) { Ok "Found the TV at $pair" }
        else { $pair = Ask "Type the IP address and port shown on the TV (like 192.168.x.x:37123)" }
        $code = Ask "Type the 6-digit pairing code shown on the TV"
        $out = (Adb pair $pair $code) -join " "
        if ($out -notmatch "Successfully paired") { Fail "Pairing didn't work ($out). Check the code and run the installer again." }
        Ok "Paired"
        $ip = $pair.Split(":")[0]
        $target = $null
        for ($i = 0; $i -lt 10 -and -not $target; $i++) {
            $found = Find-Mdns "tls-connect"
            if ($found -and $found.StartsWith("${ip}:")) { $target = $found } else { Start-Sleep 1 }
        }
        if (-not $target) {
            Say "  On the TV, go back to the Wireless debugging screen: it shows 'IP address & Port'."
            $target = Ask "Type that IP address and port (like ${ip}:41234)"
        }
    } else {
        Say ""
        Say "  Turn on 'USB debugging' or 'Network debugging' (some TVs call it 'ADB debugging')."
        Say "  The TV's IP address is under Settings > Network (like 192.168.x.x)."
        $ip = Ask "Type the TV's IP address"
        $target = "${ip}:5555"
    }
    $out = (Adb connect $target) -join " "
    if ($out -notmatch "connected") { Fail "Couldn't connect to $target ($out). Is the computer on the same network as the TV?" }
    if (-not (Wait-Authorized $target)) { Fail "The TV didn't allow the connection. Run the installer again and choose Allow on the TV." }
    $Script:Serial = $target
    $model = (Sh "getprop ro.product.model").Trim()
    $sdk = [int]((Sh "getprop ro.build.version.sdk").Trim())
    $release = (Sh "getprop ro.build.version.release").Trim()
    Ok "Connected to $model (Android $release)"
    if ($sdk -lt 28) { Fail "Veil needs Android 9 or newer; this TV has Android $release." }
    return $sdk
}

# ---- backups -----------------------------------------------------------------------------------

function TvId { (Sh "settings get secure android_id").Trim() }

function Backup-Tv($sdk) {
    $file = "$Home_\tv-backup-$(TvId).txt"
    if (Test-Path $file) { Ok "The TV's original settings were saved earlier ($file)"; return }
    Step "Saving the TV's current settings, so everything can be undone"
    $homeRole = if ($sdk -ge 29) { (Sh "cmd role get-role-holders --user 0 android.app.role.HOME").Trim() } else { "" }
    $resolved = (Sh "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME" -split "`n" | Select-Object -Last 1).Trim()
    $lines = @(
        "model=$((Sh 'getprop ro.product.model').Trim())"
        "home_role=$homeRole"
        "home_activity=$resolved"
        "screensaver_components=$((Sh 'settings get secure screensaver_components').Trim())"
        "enabled_accessibility_services=$((Sh 'settings get secure enabled_accessibility_services').Trim())"
        "accessibility_enabled=$((Sh 'settings get secure accessibility_enabled').Trim())"
        "private_dns_mode=$((Sh 'settings get global private_dns_mode').Trim())"
        "private_dns_specifier=$((Sh 'settings get global private_dns_specifier').Trim())"
    )
    New-Item -ItemType Directory -Force $Home_ | Out-Null
    [IO.File]::WriteAllLines($file, $lines)
    Ok "Saved to $file"
}

function Read-Backup {
    $file = "$Home_\tv-backup-$(TvId).txt"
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
    $file = "$Home_\veil-settings-$(TvId).json"
    [IO.File]::WriteAllText($file, $json)
    return $file
}

function Import-VeilSettings($file) {
    $b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($file))
    $r = Sh "am broadcast -f 0x20 -n $Pkg/.SettingsTransfer -a $Pkg.IMPORT_SETTINGS --es b64 $b64"
    return $r -match "result=1"
}

# ---- install -----------------------------------------------------------------------------------

function Get-Release {
    $url = if ($env:VEIL_VERSION) { "https://api.github.com/repos/$Repo/releases/tags/v$($env:VEIL_VERSION)" }
           else { "https://api.github.com/repos/$Repo/releases/latest" }
    $rel = Invoke-RestMethod $url -Headers @{ "User-Agent" = "Veil-installer"; "Accept" = "application/vnd.github+json" }
    $asset = $rel.assets | Where-Object { $_.name -like "*.apk" } | Select-Object -First 1
    if (-not $asset) { Fail "The release has no APK file." }
    return @{ Version = $rel.tag_name; Url = $asset.browser_download_url; Sha = ("$($asset.digest)" -replace "^sha256:", ""); Name = $asset.name }
}

function Install-Veil($sdk) {
    Step "Getting the latest Veil from GitHub"
    $rel = Get-Release
    $apk = "$Home_\$($rel.Name)"
    Invoke-WebRequest $rel.Url -OutFile $apk -UseBasicParsing
    if ($rel.Sha) {
        $hash = (Get-FileHash $apk -Algorithm SHA256).Hash.ToLower()
        if ($hash -ne $rel.Sha.ToLower()) { Remove-Item $apk; Fail "The download was damaged (checksum mismatch). Run the installer again." }
    }
    Ok "Downloaded Veil $($rel.Version) (checksum verified)"

    Backup-Tv $sdk
    $installed = (Sh "pm list packages $Pkg") -match "(?m)^package:$([regex]::Escape($Pkg))\s*$"
    if ($installed) { Say "  Veil is already on this TV." }
    if (-not (YesNo "Install Veil $($rel.Version) on the TV now?")) { Fail "Stopped. Nothing was installed." }

    Step "Installing"
    $out = (Adb -s $Script:Serial install -r $apk) -join " "
    if ($out -match "INSTALL_FAILED_UPDATE_INCOMPATIBLE|signatures do not match") {
        Warn "This TV has an older Veil that was built on another computer. It has to be removed first."
        $settings = Export-VeilSettings
        if ($settings) { Ok "Saved its settings ($settings). Sign-ins and API keys are not copied: you'll reconnect them on your phone." }
        else { Warn "That Veil is too old to save its settings; you'll choose them again on your phone." }
        if (-not (YesNo "Remove the old Veil and install the official one?")) { Fail "Stopped. The old Veil is still installed." }
        Adb -s $Script:Serial uninstall $Pkg | Out-Null
        $out = (Adb -s $Script:Serial install $apk) -join " "
        if ($out -notmatch "Success") { Fail "Installing failed: $out" }
        if ($settings -and (Import-VeilSettings $settings)) { Ok "Settings restored" }
    } elseif ($out -match "INSTALL_FAILED_VERSION_DOWNGRADE") {
        Ok "This TV already has a newer Veil. Nothing to install."
    } elseif ($out -notmatch "Success") {
        Fail "Installing failed: $out"
    }
    Ok "Veil $($rel.Version) is installed"

    Step "Setting Veil up (each step can be undone with 'Remove Veil')"
    Sh "pm grant $Pkg android.permission.WRITE_SECURE_SETTINGS" | Out-Null
    Sh "pm grant $Pkg android.permission.RECORD_AUDIO" | Out-Null
    Sh "appops set $Pkg REQUEST_INSTALL_PACKAGES allow" | Out-Null
    Sh "cmd notification allow_listener $Pkg/$Pkg.MediaListener" | Out-Null
    Ok "Permissions: ad blocking, music visualizer, now playing, updates"

    $list = (Sh "settings get secure enabled_accessibility_services").Trim()
    if ($list -notmatch [regex]::Escape($A11y)) {
        $new = if ($list -eq "" -or $list -eq "null") { $A11y } else { "${list}:$A11y" }
        Sh "settings put secure enabled_accessibility_services $new" | Out-Null
    }
    Sh "settings put secure accessibility_enabled 1" | Out-Null
    Ok "Home button helper"

    if ($sdk -ge 29) { Sh "cmd role add-role-holder --user 0 android.app.role.HOME $Pkg" | Out-Null }
    Sh "cmd package set-home-activity --user 0 $Pkg/.MainActivity" | Out-Null
    Sh "settings put secure screensaver_components $Pkg/$Pkg.VeilDream" | Out-Null
    Ok "Home screen and screensaver"

    $resolved = Sh "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME"
    if ($resolved -notmatch $Pkg) { Warn "This TV still opens its own home screen first. Veil takes over when you press Home (a short flash is normal)." }
    Sh "am start -a android.intent.action.MAIN -c android.intent.category.HOME" | Out-Null

    Step "Done!"
    Say "  Veil is open on the TV. Scan the code on the screen with your phone to finish setting it up."
    Say "  Veil updates itself from now on. To remove it later, run this installer again and choose 'Remove Veil'."
    Say "  You can turn off Wireless/USB debugging on the TV now if you like; Veil doesn't need it."
}

function Remove-Veil($sdk) {
    $b = Read-Backup
    if (-not $b) { Warn "No saved settings for this TV on this computer. Veil will be removed and Android picks its defaults." }
    if (-not (YesNo "Remove Veil from the TV and restore its original settings?" $false)) { Fail "Stopped. Nothing was changed." }
    Step "Restoring the TV"
    if ($b -and $b.home_role -and $sdk -ge 29) { Sh "cmd role add-role-holder --user 0 android.app.role.HOME $($b.home_role)" | Out-Null }
    if ($b -and $b.home_activity -match "/") { Sh "cmd package set-home-activity --user 0 $($b.home_activity)" | Out-Null }
    if ($b) {
        foreach ($k in "screensaver_components") {
            if ($b[$k] -and $b[$k] -ne "null") { Sh "settings put secure $k $($b[$k])" | Out-Null } else { Sh "settings delete secure $k" | Out-Null }
        }
        foreach ($k in "private_dns_mode", "private_dns_specifier") {
            if ($b[$k] -and $b[$k] -ne "null") { Sh "settings put global $k $($b[$k])" | Out-Null } else { Sh "settings delete global $k" | Out-Null }
        }
    }
    $list = (Sh "settings get secure enabled_accessibility_services").Trim()
    $left = ($list -split ":" | Where-Object { $_ -and $_ -ne "null" -and $_ -ne $A11y }) -join ":"
    if ($left) { Sh "settings put secure enabled_accessibility_services $left" | Out-Null }
    else { Sh "settings delete secure enabled_accessibility_services" | Out-Null; Sh "settings put secure accessibility_enabled 0" | Out-Null }
    Sh "cmd notification disallow_listener $Pkg/$Pkg.MediaListener" | Out-Null
    Adb -s $Script:Serial uninstall $Pkg | Out-Null
    Ok "Veil is removed and the TV's settings are back"
    Sh "am start -a android.intent.action.MAIN -c android.intent.category.HOME" | Out-Null
}

# ---- main --------------------------------------------------------------------------------------

try {
    Write-Host ""
    Write-Host "  veil." -ForegroundColor White
    Write-Host "  A calmer, private home screen for Android TV" -ForegroundColor DarkGray
    Write-Host ""
    Say "  1) Install or update Veil"
    Say "  2) Remove Veil and restore the TV"
    $choice = Ask "Choose 1 or 2"
    if ($choice -notin "1", "2") { Fail "Please run it again and type 1 or 2." }
    Get-Adb
    $sdk = Connect-Tv
    if ($choice -eq "1") { Install-Veil $sdk } else { Remove-Veil $sdk }
} catch {
    if ("$_" -ne "stop") { Write-Host ""; Write-Host "  [x] Something went wrong: $_" -ForegroundColor Red }
} finally {
    if (Test-Path $Adb) { & $Adb kill-server 2>$null | Out-Null }
    Write-Host ""
}
