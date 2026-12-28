package dev.veil.launcher

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.toArgb
import dev.veil.launcher.data.AppEntry
import dev.veil.launcher.data.Apps
import dev.veil.launcher.data.BadClientId
import dev.veil.launcher.data.ContinueWatching
import dev.veil.launcher.data.DeviceCode
import dev.veil.launcher.data.MdbList
import dev.veil.launcher.data.WeTrakr
import dev.veil.launcher.data.Poll
import dev.veil.launcher.data.Service
import dev.veil.launcher.data.Simkl
import dev.veil.launcher.data.Tracker
import dev.veil.launcher.data.NextDnsStats
import dev.veil.launcher.data.NowPlaying
import dev.veil.launcher.data.PrivateDns
import dev.veil.launcher.data.Weather
import dev.veil.launcher.data.Tmdb
import dev.veil.launcher.data.Trakt
import dev.veil.launcher.data.VeilCache
import dev.veil.launcher.data.WatchItem
import dev.veil.launcher.ui.ThemeState
import dev.veil.launcher.ui.VeilThemeSpec
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

enum class Screen { HOME, DRAWER, CONNECT, SETUP, COMPANION, STORE, SHELF }

/** The hold-OK menu: which app it is for, and whether it was opened from the Home row. */
data class AppSheet(val app: AppEntry, val fromHome: Boolean)

/**
 * @Stable: everything the UI reads from here is Compose state (or never changes, like permissions), so
 * screens that receive this object can be skipped when nothing they show has changed.
 */
@androidx.compose.runtime.Stable
class LauncherState(private val context: Context, private val scope: CoroutineScope) {
    val trakt = Trakt(context)
    private val simkl = Simkl(context)
    private val mdblist = MdbList(context)
    private val wetrakr = WeTrakr(context)
    private val tmdb get() = Tmdb.shared
    private val prefs = context.getSharedPreferences("veil", Context.MODE_PRIVATE)

    /** The one tracker Continue Watching comes from (Trakt unless you picked another). */
    var service by mutableStateOf(Service.of(prefs.getString("tracker", null)))
        private set
    val tracker: Tracker get() = trackerFor(service)
    private fun trackerFor(s: Service): Tracker = when (s) {
        Service.TRAKT -> trakt
        Service.SIMKL -> simkl
        Service.MDBLIST -> mdblist
        Service.WETRAKR -> wetrakr
    }
    /** Whether a service has a client ID in this build (otherwise it's shown as not available). */
    fun available(s: Service) = trackerFor(s).hasKeys || s == Service.TRAKT

    /** A fresh install opens on the phone setup screen. */
    var screen by mutableStateOf(if (dev.veil.launcher.data.Config.setupDone) Screen.HOME else Screen.SETUP)
    var apps by mutableStateOf<List<AppEntry>>(emptyList())
        private set
    var items by mutableStateOf<List<WatchItem>>(emptyList())
        private set
    var focused by mutableStateOf<WatchItem?>(null)
    /** Index of the last focused Continue Watching item, for the "x of N" counter. */
    var focusedIndex by mutableStateOf(0)
    var loading by mutableStateOf(false)
        private set
    var error by mutableStateOf<String?>(null)
        private set
    var connected by mutableStateOf(tracker.isConnected)
        private set
    var deviceCode by mutableStateOf<DeviceCode?>(null)
        private set
    /** Connect screen step 1: pick Trakt, Simkl, MDBList or WeTrakr. Step 2 is the sign-in code. */
    var pickingService by mutableStateOf(true)
        private set
    var connectStatus by mutableStateOf("")
        private set
    /** Connect screen shows the "your own Trakt app" client ID field instead of a sign-in code. */
    var editingClientId by mutableStateOf(false)
        private set
    var sheet by mutableStateOf<AppSheet?>(null)

    /** Ordered package names pinned to the Home row. */
    var pins by mutableStateOf(loadPins())
        private set

    // ---- Top-bar extras: ad blocking, blocked counter, weather, now playing ----
    private val dns = PrivateDns(context)
    private val weatherSource = Weather(context)
    val nowPlaying = NowPlaying(context)
    val dnsAvailable: Boolean get() = dns.canControl
    var dnsOn by mutableStateOf(dns.isOn)
        private set
    /** When a pause ends (epoch ms), 0 when not paused. */
    var dnsResumeAt by mutableStateOf(dns.resumeAt)
        private set
    val dnsPaused: Boolean get() = dnsResumeAt > 0L && !dnsOn
    /** Updated every minute so "paused · 14 min" counts down. */
    var minuteTick by mutableStateOf(System.currentTimeMillis())
        private set
    var dnsBusy by mutableStateOf(false)
        private set
    /** Short-lived message on the privacy pill, e.g. when ad blocking had to be turned back off. */
    var dnsMessage by mutableStateOf<String?>(null)
        private set
    var blockedToday by mutableStateOf<Int?>(null)
        private set
    var weather by mutableStateOf<Weather.Now?>(null)
        private set
    /** True while the privacy pill is focused, which shows the details panel under it. */
    var privacyFocused by mutableStateOf(false)
        private set
    var dnsDetails by mutableStateOf<NextDnsStats.Details?>(null)
        private set
    val dnsProvider: String get() = if (NextDnsStats.enabled) "NextDNS" else "AdGuard DNS"
    val usesNextDns: Boolean get() = NextDnsStats.enabled
    private var lastDetails = 0L

    fun onPrivacyFocus(focused: Boolean) {
        privacyFocused = focused
        if (!focused || !NextDnsStats.enabled) return
        val now = System.currentTimeMillis()
        if (now - lastDetails < 60_000) return
        lastDetails = now
        scope.launch {
            withContext(Dispatchers.IO) { NextDnsStats.details() }?.let {
                dnsDetails = it
                blockedToday = it.blocked
            }
            withContext(Dispatchers.IO) { NextDnsStats.weekly() }?.let { setWeekly(it) }
        }
    }

    /** Last 7 days of blocking, for the privacy panel and Sunday's Ambient line. */
    var dnsWeekly by mutableStateOf<NextDnsStats.Weekly?>(null)
        private set
    private var lastWeekly = 0L
    private fun setWeekly(w: NextDnsStats.Weekly) {
        dnsWeekly = w
        VeilCache.weeklyBlocked = w.blocked
        lastWeekly = System.currentTimeMillis()
    }

    /** Snow in December, fireworks at New Year… in Veil Ambient only. */
    var seasonal by mutableStateOf(prefs.getBoolean("seasonal", true))
        private set
    fun toggleSeasonal() {
        seasonal = !seasonal
        prefs.edit().putBoolean("seasonal", seasonal).apply()
    }
    private var lastWeather = 0L
    private var lastStats = 0L

    /** Bumped every time Home is pressed, so the UI can move focus back to the start. */
    var homeTick by mutableStateOf(0)
        private set

    private var lastLoad = 0L
    private var connectJob: Job? = null

    val pinnedApps: List<AppEntry>
        get() = pins.mapNotNull { p -> apps.firstOrNull { it.pkg == p } }

    fun isPinned(app: AppEntry) = app.pkg in pins

    // ---- Pins ---------------------------------------------------------------------------------

    private fun loadPins(): List<String> {
        val saved = prefs.getString("pins", null) ?: return DEFAULT_PINS
        return saved.split('|').filter { it.isNotBlank() }
    }

    private fun savePins(list: List<String>) {
        pins = list
        prefs.edit().putString("pins", list.joinToString("|")).apply()
    }

    fun pin(app: AppEntry) { if (app.pkg !in pins) savePins(pins + app.pkg) }
    fun unpin(app: AppEntry) = savePins(pins - app.pkg)

    /** Moves a pinned app one step left (-1) or right (+1) among the apps that are installed. */
    fun move(app: AppEntry, delta: Int) {
        val visible = pinnedApps.map { it.pkg }.toMutableList()
        val i = visible.indexOf(app.pkg)
        val j = i + delta
        if (i < 0 || j !in visible.indices) return
        visible[i] = visible[j].also { visible[j] = visible[i] }
        // Keep pins for apps that are currently uninstalled at the end, so they return if reinstalled.
        savePins(visible + pins.filter { it !in visible })
    }

    // ---- Navigation ---------------------------------------------------------------------------

    fun onHomePressed() {
        if (screen == Screen.CONNECT) cancelConnect()
        // The setup screen stays until "Skip for now" or the phone's Finish: Home intents also arrive on their
        // own (the Home-button helper bringing Veil back after the TV's launcher), and must not close it.
        if (screen == Screen.SETUP) { resetIdle(); return }
        sheet = null
        watchSheet = null
        privacySheet = false
        musicSheet = false
        veilMenuOpen = false
        weatherPicker = false
        vizSettingsOpen = false
        updateDialog = false
        menuReturn = null
        resetIdle()
        screen = Screen.HOME
        homeTick++
    }

    fun refreshApps() {
        scope.launch {
            apps = withContext(Dispatchers.IO) { runCatching { Apps.load(context) }.getOrDefault(apps) }
        }
    }

    fun refreshWatching(force: Boolean = false) {
        connected = tracker.isConnected
        if (!connected || loading) return
        val now = System.currentTimeMillis()
        if (!force && now - lastLoad < 30_000) return
        lastLoad = now
        scope.launch {
            loading = true
            try {
                val source = tracker
                val result = withContext(Dispatchers.IO) { ContinueWatching.withArt(source.continueWatching(force), tmdb) }
                if (source !== tracker) return@launch // switched service while loading
                items = result
                VeilCache.items = result
                val keep = result.firstOrNull { it.key == focused?.key }
                focused = keep ?: result.firstOrNull()
                focusedIndex = if (keep != null) result.indexOf(keep) else 0
                error = null
            } catch (e: Exception) {
                error = "Couldn't reach ${service.title}"
            } finally {
                loading = false
                connected = tracker.isConnected
            }
        }
    }

    // ---- Ad blocking, counter, weather ----------------------------------------------------------

    /** One press toggles ad blocking. Turning on is verified and automatically undone if the network breaks. */
    /** OK on the pill: on â†’ off; off or paused â†’ on. */
    fun toggleDns() = changeDns(if (dns.isOn) DnsAction.OFF else DnsAction.ON)

    fun pauseDns(minutes: Int) = changeDns(DnsAction.PAUSE, minutes)
    fun turnDnsOn() = changeDns(DnsAction.ON)
    fun turnDnsOff() = changeDns(DnsAction.OFF)

    /** RESUME: a pause ran out. Unlike ON, a failure keeps the pause, so it's tried again a minute later. */
    private enum class DnsAction { ON, OFF, PAUSE, RESUME }

    private fun changeDns(action: DnsAction, minutes: Int = 0) {
        if (dnsBusy || !dns.canControl) return
        scope.launch {
            dnsBusy = true
            dnsMessage = null
            try {
                when (action) {
                    DnsAction.OFF -> { withContext(Dispatchers.IO) { dns.clearPause(); dns.turnOff() }; dev.veil.launcher.ui.Sfx.off() }
                    DnsAction.PAUSE -> { withContext(Dispatchers.IO) { dns.pause(minutes) }; dev.veil.launcher.ui.Sfx.off() }
                    DnsAction.ON -> {
                        withContext(Dispatchers.IO) { dns.clearPause() }
                        val ok = withContext(Dispatchers.IO) { dns.turnOnSafely() }
                        if (!ok) { dev.veil.launcher.ui.Sfx.error(); flash("Ad blocking failed, turned off") }
                        else { dev.veil.launcher.ui.Sfx.on(); lastStats = 0; refreshExtras() }
                    }
                    DnsAction.RESUME -> {
                        if (withContext(Dispatchers.IO) { dns.turnOnSafely() }) {
                            withContext(Dispatchers.IO) { dns.clearPause() }
                            lastStats = 0; refreshExtras()
                        }
                    }
                }
            } catch (e: Exception) {
                runCatching { dns.turnOff() }
                flash("Ad blocking failed, turned off")
            } finally {
                dnsOn = dns.isOn
                dnsResumeAt = dns.resumeAt
                dnsBusy = false
                lastDetails = 0
                if (privacyFocused) onPrivacyFocus(true)
            }
        }
    }

    private fun flash(msg: String) {
        dnsMessage = msg
        scope.launch { delay(6_000); if (dnsMessage == msg) dnsMessage = null }
    }

    // ---- "Update available" (Veil menu row + a dot on the "veil" button; never a popup) -----------

    /** Daily check for a newer Veil on GitHub. Default from the build (UPDATE_CHECK), switchable on the TV. */
    var updateCheck by mutableStateOf(prefs.getBoolean("update_check", BuildConfig.UPDATE_CHECK))
        private set
    private var latestUpdate by mutableStateOf(
        prefs.getString("update_sha", null)?.let {
            dev.veil.launcher.data.UpdateCheck.Update(
                it, prefs.getLong("update_time", 0), prefs.getString("update_title", "").orEmpty(),
                prefs.getInt("update_code", 0), prefs.getString("update_apk", null), prefs.getString("update_sha256", null),
                prefs.getString("update_notes", "").orEmpty(),
            )
        },
    )
    /** "Hide until the next update" belongs to the build it was chosen on; a reinstall shows it again. */
    private var hiddenUpdate by mutableStateOf(
        prefs.getString("update_hidden", null)?.takeIf { prefs.getLong("update_hidden_src", 0) == BuildConfig.SOURCE_TIME },
    )
    /** The bigger "Update available" window, opened from the Veil menu row. */
    var updateDialog by mutableStateOf(false)

    /**
     * The newer version to mention, if any. Official releases: a release with a higher version. Builds from
     * source: a source change on GitHub well after this build's own (2 h of slack: the public commit is
     * made a little after the code it publishes).
     */
    val availableUpdate: dev.veil.launcher.data.UpdateCheck.Update?
        get() = latestUpdate?.takeIf {
            updateCheck && it.id != hiddenUpdate && (
                if (BuildConfig.OFFICIAL) it.code > BuildConfig.VERSION_CODE
                else it.code == 0 && it.time > BuildConfig.SOURCE_TIME * 1000 + 2 * 3600_000L
            )
        }

    /** Official releases: download and install the update (Android may ask to confirm). */
    fun installUpdate() {
        val u = availableUpdate ?: return
        val apk = u.apk ?: return
        if (!dev.veil.launcher.data.SelfUpdate.allowed(context)) {
            if (!dev.veil.launcher.data.SelfUpdate.openPermission(context))
                showToast("Allow Veil to install apps in the TV's settings (Security, Unknown sources)")
            return
        }
        scope.launch(Dispatchers.IO) { dev.veil.launcher.data.SelfUpdate.run(context, apk, u.sha256) }
    }

    fun toggleUpdateCheck() {
        updateCheck = !updateCheck
        prefs.edit().putBoolean("update_check", updateCheck).putLong("update_checked", 0).apply()
        if (updateCheck) checkForUpdate()
    }

    /** "Hide until the next update": forgets this one; a newer commit shows again. */
    fun hideUpdate() {
        hiddenUpdate = latestUpdate?.id
        prefs.edit().putString("update_hidden", hiddenUpdate).putLong("update_hidden_src", BuildConfig.SOURCE_TIME).apply()
    }

    /** True while "Check for updates now" is asking GitHub. */
    var updateChecking by mutableStateOf(false)
        private set
    /** When GitHub was last asked (either way), for the menu. */
    val lastUpdateCheck: Long get() = prefs.getLong("update_checked", 0)

    /** "Check for updates now" in the Veil menu: asks GitHub right away and says what it found. */
    fun checkForUpdateNow() {
        if (updateChecking) return
        updateChecking = true
        scope.launch {
            val u = withContext(Dispatchers.IO) { dev.veil.launcher.data.UpdateCheck.latest() }
            updateChecking = false
            if (u == null) { showToast("Couldn't reach GitHub. Try again in a moment"); return@launch }
            prefs.edit().putLong("update_checked", System.currentTimeMillis()).apply()
            saveUpdate(u)
            // Asked on purpose: show it even if it was hidden before.
            if (hiddenUpdate == u.id) { hiddenUpdate = null; prefs.edit().remove("update_hidden").apply() }
            if (availableUpdate != null) updateDialog = true
            else showToast("Veil ${BuildConfig.VERSION_NAME} is the newest version")
        }
    }

    /** At most once a day, never in the first minutes after boot, silent on any failure. */
    private fun checkForUpdate() {
        if (!updateCheck) return
        val now = System.currentTimeMillis()
        if (android.os.SystemClock.elapsedRealtime() < 3 * 60_000L) return
        if (now - prefs.getLong("update_checked", 0) < 24 * 3600_000L) return
        prefs.edit().putLong("update_checked", now).apply()
        scope.launch {
            val u = withContext(Dispatchers.IO) { dev.veil.launcher.data.UpdateCheck.latest() } ?: return@launch
            saveUpdate(u)
        }
    }

    private fun saveUpdate(u: dev.veil.launcher.data.UpdateCheck.Update) {
        latestUpdate = u
        prefs.edit().putString("update_sha", u.id).putLong("update_time", u.time).putString("update_title", u.title)
            .putInt("update_code", u.code).putString("update_apk", u.apk).putString("update_sha256", u.sha256)
            .putString("update_notes", u.notes).apply()
    }

    /** Ambient's slideshow: striking photos from Wallhaven (on), or the Continue Watching artwork (off). */
    var ambientPhotos by mutableStateOf(prefs.getBoolean("ambient_photos", true))
        private set
    private val wallhaven = dev.veil.launcher.data.Wallhaven(context)
    var photos by mutableStateOf(wallhaven.photos())
        private set
    private var photoJob: Job? = null
    fun toggleAmbientPhotos() {
        ambientPhotos = !ambientPhotos
        prefs.edit().putBoolean("ambient_photos", ambientPhotos).apply()
        refreshPhotos()
    }
    /** Runs at most once a day inside [Wallhaven.refresh]; this just makes sure one pass runs at a time. */
    private fun refreshPhotos() {
        if (!ambientPhotos || photoJob?.isActive == true) return
        photoJob = scope.launch {
            withContext(Dispatchers.IO) {
                runCatching { wallhaven.refresh { p -> scope.launch { photos = p } } }
            }
        }
    }

    /** Weather every 30 min, blocked counter every 5 min. Cheap to call often. */
    fun refreshExtras() {
        checkForUpdate()
        refreshPhotos()
        dnsOn = dns.isOn
        dnsResumeAt = dns.resumeAt
        val now = System.currentTimeMillis()
        minuteTick = now
        // A pause that ran out but couldn't resume yet (alarm delayed, or the TV was offline): try now, once
        // the network is up. Waking from standby, Wi-Fi often needs a few seconds; until then, wait.
        if (dnsResumeAt in 1..now && !dnsOn && !dnsBusy && dns.networkReady) changeDns(DnsAction.RESUME)
        if (weatherSource.enabled && now - lastWeather > 30 * 60_000) {
            lastWeather = now
            scope.launch { withContext(Dispatchers.IO) { weatherSource.current() }?.let { weather = it; fahrenheit = it.fahrenheit; VeilCache.weather = it } }
        }
        if (NextDnsStats.enabled && now - lastWeekly > 30 * 60_000) {
            lastWeekly = now
            scope.launch { withContext(Dispatchers.IO) { NextDnsStats.weekly() }?.let { setWeekly(it) } }
        }
        if (NextDnsStats.enabled && dnsOn && now - lastStats > 5 * 60_000) {
            lastStats = now
            scope.launch {
                blockedToday = withContext(Dispatchers.IO) { NextDnsStats.blockedLast24h() } ?: blockedToday
                VeilCache.blocked = blockedToday
            }
        }
    }

    // ---- Hold-OK menus on the top-bar pills ------------------------------------------------------

    var privacySheet by mutableStateOf(false)
    var musicSheet by mutableStateOf(false)
    /** Hold menu for a Continue Watching card. */
    var watchSheet by mutableStateOf<WatchItem?>(null)

    // ---- Short confirmation message at the bottom of the screen ----
    var toast by mutableStateOf<String?>(null)
        private set
    private var toastJob: Job? = null
    fun showToast(msg: String) {
        toast = msg
        toastJob?.cancel()
        toastJob = scope.launch { delay(3_500); toast = null }
    }

    // ---- Continue Watching actions (written to the tracker, not just hidden here) ----

    private fun label(item: WatchItem) = if (item.isMovie) item.title else "${item.title} S${item.season} E${item.episode}"

    /** Adds it to your watch history on the tracker; the row then moves on to the next episode. */
    fun markWatched(item: WatchItem) = trackerAction(item, "Marked ${label(item)} as watched") { tracker.markWatched(item) }

    /** Clears progress on the tracker and takes the show out of its Up Next. */
    fun removeFromRow(item: WatchItem) = trackerAction(item, "Removed ${item.title} from Continue Watching") { tracker.removeFromProgress(item) }

    private fun trackerAction(item: WatchItem, done: String, call: () -> Boolean) {
        items = items.filterNot { it.key == item.key }          // instant feedback
        if (focused?.key == item.key) focused = items.firstOrNull()
        scope.launch {
            val ok = withContext(Dispatchers.IO) { runCatching(call).getOrDefault(false) }
            if (ok) { dev.veil.launcher.ui.Sfx.success(); showToast(done) }
            else { dev.veil.launcher.ui.Sfx.error(); showToast("Couldn't reach ${service.title}. Nothing was changed") }
            lastLoad = 0
            refreshWatching(force = true)                          // pick up the next episode / restore on failure
        }
    }

    // ---- Interface sounds ----
    var sounds by mutableStateOf(dev.veil.launcher.ui.Sfx.enabled)
        private set
    fun toggleSounds() {
        sounds = !sounds
        dev.veil.launcher.ui.Sfx.setEnabled(context, sounds)
        if (sounds) dev.veil.launcher.ui.Sfx.on()
    }

    // ---- Lyrics ----
    /** Synced lyrics next to the album art in Veil music mode. */
    var lyricsMusic by mutableStateOf(context.getSharedPreferences("veil", Context.MODE_PRIVATE).getBoolean("lyrics_music", true))
        private set
    fun toggleLyricsMusic() {
        lyricsMusic = !lyricsMusic
        context.getSharedPreferences("veil", Context.MODE_PRIVATE).edit().putBoolean("lyrics_music", lyricsMusic).apply()
        if (lyricsMusic) dev.veil.launcher.ui.Sfx.on() else dev.veil.launcher.ui.Sfx.off()
    }

    // ---- Colours from artwork ----
    val artColors: Boolean get() = dev.veil.launcher.ui.ArtTint.enabled
    fun toggleArtColors() {
        val on = !artColors
        dev.veil.launcher.ui.ArtTint.setEnabled(context, on)
        if (on) dev.veil.launcher.ui.Sfx.on() else dev.veil.launcher.ui.Sfx.off()
    }

    // ---- Veil menu (drops down from the wordmark) -------------------------------------------------

    var veilMenuOpen by mutableStateOf(false)
    /** Bumped when OK opens the Veil menu, so focus moves into it. */
    var veilMenuFocusTick by mutableStateOf(0)
    var vizSettingsOpen by mutableStateOf(false)
    /** Which Veil-menu button should get focus back after its window closes ("viz", "weather"). */
    var menuReturn by mutableStateOf<String?>(null)
    /** True while the wordmark (or its menu) has focus; used to undo Android's default focus landing there. */
    var wordmarkFocused = false
    /** The last item used on Home ("app:<pkg>", "cw:<key>", "all-apps"); Home returns focus to it. */
    var lastFocusKey: String? = null
    var weatherPicker by mutableStateOf(false)
    var weatherPlace by mutableStateOf(weatherSource.placeName)
        private set
    val weatherHasOverride: Boolean get() = weatherSource.hasOverride
    val weatherDefault: String get() = weatherSource.defaultName

    fun setWeatherPlace(place: Weather.Place) {
        weatherSource.setOverride(place)
        afterWeatherChange()
    }

    fun resetWeatherPlace() {
        weatherSource.clearOverride()
        afterWeatherChange()
    }

    var fahrenheit by mutableStateOf(weatherSource.fahrenheit)
        private set

    fun chooseFahrenheit(on: Boolean) {
        weatherSource.fahrenheit = on
        fahrenheit = on
        weather = weather?.copy(fahrenheit = on)
        VeilCache.weather = weather
    }

    private fun afterWeatherChange() {
        weatherPlace = weatherSource.placeName
        fahrenheit = weatherSource.fahrenheit
        weather = null
        VeilCache.weather = null
        lastWeather = 0
        refreshExtras()
    }

    fun setTheme(theme: VeilThemeSpec) = ThemeState.set(context, theme)

    /** Music mode in Veil Ambient: "veil" (album art) or "viz" (visualizer). */
    var musicStyle by mutableStateOf(prefs.getString("music_style", "veil") ?: "veil")
        private set
    val visualizerAllowed: Boolean
        get() = visualizerSupported &&
            context.checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) == android.content.pm.PackageManager.PERMISSION_GRANTED

    /** False on TVs without OpenGL ES 3.0 (the visualizer can't run there). */
    val visualizerSupported: Boolean by lazy { dev.veil.launcher.viz.VizSettings.supported(context) }

    fun chooseMusicStyle(style: String) {
        musicStyle = style
        prefs.edit().putString("music_style", style).apply()
    }

    /** Moves focus back to the first Continue Watching pill (e.g. after closing a menu). */
    fun focusHome() { homeTick++ }

    // ---- Veil Ambient (idle mode / music mode) ---------------------------------------------------

    var ambient by mutableStateOf(false)
        private set
    private var lastInput = System.currentTimeMillis()
    private var swallowKey: Int? = null

    /** Previous / play-pause / next in Ambient's Veil music mode (the visualizer has none). */
    val musicControls = dev.veil.launcher.ui.MusicControls(nowPlaying)

    fun startAmbient() { ambient = true }

    /**
     * False while Veil's window is hidden (the screensaver or another app on top). Ambient is then removed
     * outright: Android freezes animations in a hidden window, so its slideshow kept loading a photo every
     * 30 s into a crossfade that never finished. Under the screensaver they piled up, all still drawn,
     * until the TV ran out of memory and froze.
     */
    var visible by mutableStateOf(true)

    // ---- Wake-up intro -----------------------------------------------------------------------------

    enum class Intro { NONE, ARMED, PLAYING }
    /** ARMED = screen went off; shows a plain background so waking never flashes the old Home first. */
    var intro by mutableStateOf(Intro.NONE)
    private var screenOffAt = 0L
    private var screenOnAt = 0L

    fun playIntro() { ambient = false; intro = Intro.PLAYING }

    fun onScreenOff() {
        screenOffAt = android.os.SystemClock.elapsedRealtime()
        intro = Intro.ARMED
    }

    fun onScreenOn(veilResumed: Boolean) {
        screenOnAt = android.os.SystemClock.elapsedRealtime()
        if (intro == Intro.ARMED && veilResumed) playIntro()
    }

    /** Veil came to the front: play the intro if this is a wake-up, otherwise drop the armed state. */
    fun onResumedForIntro() {
        if (intro != Intro.ARMED) return
        val now = android.os.SystemClock.elapsedRealtime()
        when {
            screenOnAt < screenOffAt -> scope.launch {     // screen-on broadcast still on its way
                delay(1_500)
                if (intro == Intro.ARMED) playIntro()
            }
            now - screenOnAt < 15_000 -> playIntro()       // woke up and landed (or came back) Home
            else -> intro = Intro.NONE                     // TV woke into another app a while ago
        }
    }

    /** Called for every key the activity receives. Returns true if the key should be swallowed. */
    fun onKey(keyCode: Int, down: Boolean, repeat: Boolean = false): Boolean {
        lastInput = System.currentTimeMillis()
        if (intro == Intro.ARMED) intro = Intro.NONE         // never leave a blank screen up
        if (down && intro == Intro.PLAYING) {               // any button skips the intro
            intro = Intro.NONE
            swallowKey = keyCode
            return true
        }
        if (!down) musicControls.onKeyUp()
        if (down && ambient && !(musicStyle == "viz" && visualizerAllowed) && musicControls.onKeyDown(keyCode, repeat)) {
            swallowKey = keyCode
            return true
        }
        if (down && ambient) {
            ambient = false
            swallowKey = keyCode
            return true
        }
        if (!down && swallowKey == keyCode) {
            swallowKey = null
            return true
        }
        return false
    }

    fun resetIdle() { lastInput = System.currentTimeMillis(); ambient = false }

    /** Music playing: ambient after 30 s idle on Home. Otherwise after 5 min. */
    fun checkIdle() {
        if (ambient || screen != Screen.HOME || sheet != null || privacySheet || musicSheet || weatherPicker ||
            vizSettingsOpen || updateDialog || watchSheet != null
        ) return
        val idle = System.currentTimeMillis() - lastInput
        val playing = nowPlaying.track?.playing == true
        if ((playing && idle >= 30_000) || idle >= 5 * 60_000) ambient = true
    }

    fun openNowPlayingApp() {
        val pkg = nowPlaying.track?.pkg ?: return
        val pm = context.packageManager
        (pm.getLeanbackLaunchIntentForPackage(pkg) ?: pm.getLaunchIntentForPackage(pkg))
            ?.let { start(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }

    // ---- Tracker sign-in (Trakt, Simkl, MDBList, WeTrakr) ----------------------------------------

    /** Opens the Connect screen on the service picker. */
    fun startConnect() {
        sheet = null
        connectJob?.cancel()
        deviceCode = null
        editingClientId = false
        connectStatus = ""
        pickingService = true
        screen = Screen.CONNECT
    }

    /**
     * Picks the service and starts its sign-in. Only one is connected at a time: choosing a different one
     * signs out of the current one here (your history stays on that service).
     */
    fun chooseService(s: Service) {
        // Never sign out of the current service for one that can't sign in.
        if (!available(s)) { showToast("${s.title} isn't set up in this version of Veil yet"); return }
        if (s == service && connected) { cancelConnect(); return } // already connected: nothing to do
        if (s != service) {
            tracker.disconnect()
            service = s
            prefs.edit().putString("tracker", s.id).apply()
            connected = false
            items = emptyList()
            VeilCache.items = emptyList()
            focused = null
            focusedIndex = 0
            lastLoad = 0
        }
        pickingService = false
        beginSignIn()
    }

    /**
     * Starts the sign-in. [onTv]: the Connect screen shows the code (and goes Home when done); otherwise
     * the phone setup page shows it and the TV stays where it is.
     */
    private fun beginSignIn(onTv: Boolean = true) {
        val t = tracker
        val name = t.service.title
        editingClientId = false
        deviceCode = null
        if (onTv) screen = Screen.CONNECT
        if (!t.hasKeys) {
            connectStatus = ""
            if (t.service == Service.TRAKT) editClientId()
            else connectStatus = "$name isn't set up in this version of Veil yet."
            return
        }
        connectStatus = "Getting a code…"
        connectJob?.cancel()
        connectJob = scope.launch {
            try {
                val dc = withContext(Dispatchers.IO) { t.requestDeviceCode() }
                deviceCode = dc
                connectStatus = "Waiting for you to approve…"
                var interval = dc.interval.coerceAtLeast(1)
                val end = System.currentTimeMillis() + dc.expiresIn * 1000L
                while (System.currentTimeMillis() < end) {
                    delay(interval * 1000L)
                    when (withContext(Dispatchers.IO) { runCatching { t.pollDeviceToken(dc) }.getOrDefault(Poll.PENDING) }) {
                        Poll.AUTHORIZED -> {
                            connected = true
                            deviceCode = null
                            connectStatus = ""
                            if (onTv) screen = Screen.HOME
                            refreshWatching(force = true)
                            return@launch
                        }
                        Poll.SLOW_DOWN -> interval += 5
                        Poll.FAILED -> { connectStatus = "Sign-in was denied or the code expired. Press Back and try again."; return@launch }
                        Poll.PENDING -> Unit
                    }
                }
                connectStatus = "The code expired. Press Back and try again."
            } catch (e: BadClientId) {
                if (t.service == Service.TRAKT) {
                    connectStatus = "Trakt didn't accept this client ID. Check it and enter it again."
                    editClientId()
                } else {
                    connectStatus = "$name didn't accept Veil's app ID. Please report this on GitHub."
                }
            } catch (e: Exception) {
                connectStatus = "Couldn't reach $name. Check the network and try again."
            }
        }
    }

    /** Back on the Connect screen: from a sign-in code to the picker, from the picker to Home. */
    fun connectBack() {
        if (pickingService) cancelConnect()
        else { connectJob?.cancel(); deviceCode = null; editingClientId = false; connectStatus = ""; pickingService = true }
    }

    /** Shows the client ID field (stops any sign-in in progress). */
    fun editClientId() {
        connectJob?.cancel()
        deviceCode = null
        editingClientId = true
    }

    /** Switches Trakt app (null: back to Veil's shared one), then starts sign-in with it. */
    fun saveClientId(id: String?) {
        trakt.setClientId(id)
        connected = false
        items = emptyList()
        focused = null
        focusedIndex = 0
        beginSignIn()
    }

    fun cancelConnect() {
        connectJob?.cancel()
        deviceCode = null
        editingClientId = false
        pickingService = true
        screen = Screen.HOME
    }

    fun disconnect() {
        tracker.disconnect()
        connected = false
        items = emptyList()
        focused = null
        focusedIndex = 0
    }

    // ---- Phone setup page (see setup/SetupServer.kt) -----------------------------------------------

    /** Picks a tracker from the phone and starts its sign-in there (the code is shown on the phone). */
    private fun phoneSignIn(s: Service) {
        if (!available(s)) return
        if (s != service) {
            tracker.disconnect()
            service = s
            prefs.edit().putString("tracker", s.id).apply()
            connected = false
            items = emptyList(); VeilCache.items = emptyList()
            focused = null; focusedIndex = 0; lastLoad = 0
        } else if (connected) return
        beginSignIn(onTv = false)
    }

    /** NextDNS for ad blocking (checked on the phone first). If ad blocking is on, it switches over now. */
    fun useNextDns(profile: String, apiKey: String) {
        dev.veil.launcher.data.Config.setNextDns(profile, apiKey)
        afterDnsProviderChange()
    }

    private fun useAdGuard() {
        dev.veil.launcher.data.Config.clearNextDns()
        afterDnsProviderChange()
    }

    private fun afterDnsProviderChange() {
        val wasOn = Settings.Global.getString(context.contentResolver, "private_dns_mode") == "hostname"
        blockedToday = null; dnsDetails = null; dnsWeekly = null
        lastStats = 0; lastWeekly = 0; lastDetails = 0
        if (wasOn) turnDnsOn() else dnsOn = dns.isOn
    }

    /** Everything the phone setup page shows, as JSON. */
    fun setupState(): org.json.JSONObject {
        val j = org.json.JSONObject()
        val theme = dev.veil.launcher.ui.ThemeState.current
        fun hex(c: androidx.compose.ui.graphics.Color) = "#%06X".format(c.toArgb() and 0xFFFFFF)
        j.put("device", android.os.Build.MODEL).put("version", BuildConfig.VERSION_NAME)
        j.put("look", org.json.JSONObject().put("bg", hex(theme.bg)).put("accent", hex(theme.accent)))
        val dc = deviceCode
        j.put("tracker", org.json.JSONObject()
            .put("service", service.id).put("connected", connected).put("status", connectStatus)
            .put("services", org.json.JSONArray().apply {
                Service.entries.filter { available(it) }.forEach { put(org.json.JSONObject().put("id", it.id).put("title", it.title).put("blurb", it.blurb)) }
            })
            .put("code", dc?.let { org.json.JSONObject().put("user", it.userCode).put("url", it.url).put("link", it.qrUrl) }))
        j.put("tmdb", org.json.JSONObject()
            .put("connected", dev.veil.launcher.data.TmdbAccount.isConnected)
            .put("user", dev.veil.launcher.data.TmdbAccount.username ?: "")
            .put("ownKey", dev.veil.launcher.data.Config.usingOwnTmdbKey))
        j.put("player", org.json.JSONObject().put("id", player.id).put("players", org.json.JSONArray().apply {
            Player.entries.forEach { put(org.json.JSONObject().put("id", it.id).put("title", playerTitle(it)).put("installed", isInstalled(it))) }
        }))
        j.put("dns", org.json.JSONObject()
            .put("canControl", dns.canControl).put("on", dns.isOn)
            .put("provider", if (NextDnsStats.enabled) "nextdns" else "adguard")
            .put("profile", dev.veil.launcher.data.Config.nextDnsProfile))
        j.put("themes", org.json.JSONArray().apply {
            dev.veil.launcher.ui.Themes.all.forEach { put(org.json.JSONObject().put("id", it.id).put("name", it.name).put("bg", hex(it.bg)).put("accent", hex(it.accent))) }
        }).put("theme", theme.id)
        j.put("ambientPhotos", ambientPhotos)
        j.put("music", org.json.JSONObject().put("style", musicStyle).put("visualizer", visualizerSupported))
        j.put("weather", weatherPlace ?: "").put("fahrenheit", fahrenheit)
        j.put("sounds", sounds).put("seasonal", seasonal).put("updates", updateCheck)
        j.put("christmas", org.json.JSONObject()
            .put("season", dev.veil.launcher.viz.VizSettings.christmasSeason()).put("on", dev.veil.launcher.viz.VizSettings.christmas))
        j.put("graphics", org.json.JSONObject()
            .put("mode", dev.veil.launcher.data.Config.graphics).put("autoLite", dev.veil.launcher.data.Config.autoLite)
            .put("measured", dev.veil.launcher.data.Config.measured))
        return j
    }

    /** A change from the phone setup page (network checks were already done by the server). */
    fun setupAction(b: org.json.JSONObject): org.json.JSONObject {
        val ok = org.json.JSONObject().put("ok", true)
        val on = b.optBoolean("on")
        when (b.optString("do")) {
            "tracker.start" -> phoneSignIn(Service.of(b.optString("id")))
            "tracker.cancel" -> { connectJob?.cancel(); deviceCode = null; connectStatus = "" }
            "tracker.disconnect" -> disconnect()
            "player" -> Player.entries.firstOrNull { it.id == b.optString("id") }?.let { choosePlayer(it) }
            "dns.adguard" -> useAdGuard()
            "dns.on" -> if (on) turnDnsOn() else turnDnsOff()
            "theme" -> dev.veil.launcher.ui.Themes.all.firstOrNull { it.id == b.optString("id") }?.let { setTheme(it) }
            "ambient" -> if (ambientPhotos != on) toggleAmbientPhotos()
            "music" -> b.optString("style").takeIf { it == "veil" || it == "viz" }?.let { chooseMusicStyle(it) }
            "weather.set" -> setWeatherPlace(Weather.Place(b.optString("name"), b.optString("region"), b.optDouble("lat"), b.optDouble("lon"), b.optString("country")))
            "weather.clear" -> resetWeatherPlace()
            "weather.unit" -> chooseFahrenheit(on)
            "sounds" -> if (sounds != on) toggleSounds()
            "seasonal" -> if (seasonal != on) toggleSeasonal()
            "updates" -> if (updateCheck != on) toggleUpdateCheck()
            "christmas" -> { dev.veil.launcher.viz.VizSettings.christmas = on; dev.veil.launcher.viz.VizSettings.save(context) }
            "graphics" -> b.optString("mode").takeIf { it in listOf("auto", "full", "lite") }?.let { dev.veil.launcher.data.Config.chooseGraphics(it) }
            "done" -> finishSetup()
            else -> return org.json.JSONObject().put("error", "unknown action")
        }
        return ok
    }

    /** Leaves the setup screen for Home; setup counts as done (it can be opened again from the Veil menu). */
    fun finishSetup() {
        dev.veil.launcher.data.Config.setSetupDone()
        if (screen == Screen.SETUP) { screen = Screen.HOME; homeTick++ }
    }

    fun openSetup() {
        sheet = null; veilMenuOpen = false
        screen = Screen.SETUP
    }

    /** The Store button next to the Veil menu. */
    fun openStore() {
        sheet = null; veilMenuOpen = false
        screen = Screen.STORE
        refreshStore(maxAge = 30 * 60_000L)
    }

    // ---- The Shelf ------------------------------------------------------------------------------

    /** The card at the end of Continue Watching is selected: Home shows the shelf instead of a show. */
    var shelfFocused by mutableStateOf(false)
    /** Where you were: the shelf, and the film (TMDB id) in front on each (kept while Veil runs). */
    var shelfRow: String? = null
    val shelfPicked = HashMap<String, Int>()

    /** The film that was in front last time, else the first one on the first shelf. */
    val shelfFront: dev.veil.launcher.data.Shelf.Film? get() {
        val rows = dev.veil.launcher.data.Shelf.rows
        val row = rows.firstOrNull { it.key == shelfRow } ?: rows.firstOrNull()
        return row?.films?.let { f -> f.firstOrNull { it.id == shelfPicked[row.key] } ?: f.firstOrNull() }
    }

    fun openShelf() {
        sheet = null; veilMenuOpen = false
        screen = Screen.SHELF
    }

    /** From The Shelf's Genres page, when you leave it. */
    fun setShelfGenres(always: Set<Int>, never: Set<Int>) {
        val shelf = dev.veil.launcher.data.Shelf
        if (always == shelf.always && never == shelf.never) return
        showToast("Changing the shelves…")
        scope.launch(Dispatchers.IO) { shelf.setGenres(always, never) }
    }

    /** "Seen it" on The Shelf: takes the film off and marks it as watched on the tracker, if one is connected. */
    fun seenFilm(film: dev.veil.launcher.data.Shelf.Film) {
        val shelf = dev.veil.launcher.data.Shelf
        val to = tracker.takeIf { it.isConnected }
        scope.launch {
            withContext(Dispatchers.IO) { shelf.markSeen(film) }
            val done = to != null && withContext(Dispatchers.IO) {
                runCatching {
                    to.markWatched(WatchItem(isMovie = true, title = film.title, traktId = null, imdb = shelf.detail(film.id)?.imdb, tmdb = film.id))
                }.getOrDefault(false)
            }
            android.util.Log.i("VeilShelf", "seen it: " + (if (to == null) "kept on this TV" else "${to.service.title} " + (if (done) "has it" else "couldn't be reached")))
            withContext(Dispatchers.IO) { shelf.seenSaved(film, onTracker = done) }
            showToast(when {
                done -> "Marked ${film.title} as watched on ${to!!.service.title}"
                to != null -> "Off the shelf. Couldn't reach ${to.service.title} to mark it as watched"
                else -> "${film.title} won't be on the shelf again"
            })
        }
    }

    /** "Hide it" on The Shelf: off it for good, and the next film joins at the end. */
    fun hideFilm(film: dev.veil.launcher.data.Shelf.Film) {
        showToast("Hidden. You can bring it back on the Genres page")
        scope.launch(Dispatchers.IO) { dev.veil.launcher.data.Shelf.hide(film); dev.veil.launcher.data.Shelf.refresh() }
    }

    /** The player a film opens in. */
    val filmPlayer: String get() = effectivePlayer().title

    /** Straight to the film's streams in the chosen player. */
    fun playFilm(film: dev.veil.launcher.data.Shelf.Film) {
        if (!isInstalled(effectivePlayer())) {
            dev.veil.launcher.ui.Sfx.error()
            showToast("Films play in Nuvio or Stremio. Nuvio is in the Store")
            return
        }
        scope.launch {
            val imdb = withContext(Dispatchers.IO) { dev.veil.launcher.data.Shelf.detail(film.id)?.imdb }
            if (imdb == null) { showToast("Couldn't look up ${film.title}. Try again"); return@launch }
            open(WatchItem(isMovie = true, title = film.title, traktId = null, imdb = imdb, tmdb = film.id))
        }
    }

    /** True while Veil's window is in front (between onResume and onPause). */
    @Volatile var inFront = false
    private var storeJob: Job? = null

    /**
     * Store list at most every 6 h; then automatic updates of the apps the Store installed, but only once Veil
     * has stayed in front for 2 minutes (so an app about to be opened is never replaced under the person).
     */
    fun refreshStore(force: Boolean = false, maxAge: Long = 6 * 3600_000L) {
        storeJob?.cancel()
        storeJob = scope.launch {
            withContext(Dispatchers.IO) { dev.veil.launcher.data.Store.refresh(force, maxAge) }
            delay(2 * 60_000L)
            if (!inFront) return@launch
            val playing = nowPlaying.track?.pkg
            withContext(Dispatchers.IO) { dev.veil.launcher.data.Store.autoUpdate(playing) }
        }
    }

    /** Veil menu → Phone companion: the pairing QR and the list of paired phones. */
    fun openCompanion() {
        sheet = null; veilMenuOpen = false
        screen = Screen.COMPANION
    }

    // ---- Launching ----------------------------------------------------------------------------

    fun launch(app: AppEntry) = start(Intent(app.launch).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))

    fun openSettings() = start(Intent(Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))

    fun openAppInfo(app: AppEntry) = start(
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${app.pkg}"))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
    )

    // ---- Which app plays Continue Watching (chosen once in the Veil menu) ----

    /** Apps that can open the exact episode/movie from an IMDb id. */
    enum class Player(val id: String, val title: String, val pkg: String) {
        NUVIO("nuvio", "Nuvio", NUVIO_PKG),
        STREMIO("stremio", "Stremio", STREMIO_PKG),
    }

    var player by mutableStateOf(Player.entries.firstOrNull { it.id == prefs.getString("player", null) } ?: Player.NUVIO)
        private set

    fun isInstalled(p: Player): Boolean =
        if (p == Player.NUVIO) nuvioApps().isNotEmpty()
        else runCatching { context.packageManager.getPackageInfo(p.pkg, 0); true }.getOrDefault(false)

    fun choosePlayer(p: Player) {
        if (!isInstalled(p)) { dev.veil.launcher.ui.Sfx.error(); showToast("${p.title} isn't installed on this TV"); return }
        // Nuvio picked again with several Nuvio builds installed: switch to the next one.
        if (p == Player.NUVIO && player == p) {
            val apps = nuvioApps()
            if (apps.size > 1) {
                val next = apps[(apps.indexOfFirst { it.pkg == nuvioApp()?.pkg } + 1) % apps.size]
                nuvioPkg = next.pkg
                prefs.edit().putString("nuvio_pkg", next.pkg).apply()
                showToast("Shows open in ${next.label}")
            }
        }
        player = p
        prefs.edit().putString("player", p.id).apply()
    }

    // ---- Nuvio and its forks ----
    // Forks usually only rename the package (applicationId) and keep the code, so they take the same extras.

    data class NuvioApp(val pkg: String, val activity: String, val label: String)

    /** The Nuvio build chosen by pressing the Nuvio chip again (only matters when several are installed). */
    var nuvioPkg by mutableStateOf(prefs.getString("nuvio_pkg", null))
        private set

    /** Installed Nuvio builds, the official one first: anything launchable named "nuvio" or built from Nuvio's code. */
    fun nuvioApps(): List<NuvioApp> {
        val pm = context.packageManager
        return listOf(Intent.CATEGORY_LEANBACK_LAUNCHER, Intent.CATEGORY_LAUNCHER)
            .flatMap { pm.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(it), 0) }
            .mapNotNull { it.activityInfo }
            .filter { it.packageName.contains("nuvio", ignoreCase = true) || it.name.startsWith("$NUVIO.") }
            .distinctBy { it.packageName }
            .map { NuvioApp(it.packageName, it.name, it.loadLabel(pm).toString()) }
            .sortedBy { if (it.pkg == NUVIO) 0 else 1 }
    }

    /** The chosen Nuvio build, or the first one installed. */
    fun nuvioApp(): NuvioApp? = nuvioApps().let { apps -> apps.firstOrNull { it.pkg == nuvioPkg } ?: apps.firstOrNull() }

    /** Chip label: just "Nuvio", unless several builds are installed. */
    fun playerTitle(p: Player): String {
        if (p != Player.NUVIO) return p.title
        val apps = nuvioApps()
        return if (apps.size > 1) nuvioApp()?.let { "Nuvio · ${it.label}" } ?: p.title else p.title
    }

    /** The chosen player, or another supported one if it was uninstalled. */
    private fun effectivePlayer(): Player =
        if (isInstalled(player)) player else Player.entries.firstOrNull { isInstalled(it) } ?: player

    /** Opens the item in the chosen player, straight to its streams. */
    fun open(item: WatchItem) {
        if (effectivePlayer() == Player.STREMIO) openInStremio(item) else openInNuvio(item)
    }

    /** A movie's or show's own page in the chosen player (phone companion search). */
    fun openDetails(isMovie: Boolean, imdb: String, title: String) {
        if (effectivePlayer() == Player.STREMIO) {
            val i = Intent(Intent.ACTION_VIEW, Uri.parse("stremio:///detail/${if (isMovie) "movie" else "series"}/$imdb"))
                .setPackage(STREMIO_PKG).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            if (!start(i)) context.packageManager.getLeanbackLaunchIntentForPackage(STREMIO_PKG)?.let { start(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
            return
        }
        // Nuvio's own deep link (nuvio://movie/tt… or nuvio://series/tt…) opens the details page, also when Nuvio is
        // already running: its launch extras without launchMode=stream only work on a fresh start.
        val app = nuvioApp()
        val pkg = app?.pkg ?: NUVIO
        val uri = Uri.parse("nuvio://${if (isMovie) "movie" else "series"}/$imdb")
        fun details(activity: String?) = start(
            Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .apply { if (activity != null) setClassName(pkg, activity) else setPackage(pkg) },
        )
        if (!details("$NUVIO.MainActivity") && (app == null || !details(app.activity)) && !details(null))
            context.packageManager.getLeanbackLaunchIntentForPackage(pkg)?.let { start(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }

    /** stremio:///detail/{type}/{imdb}/{videoId}: the episode's (or movie's) stream list. */
    private fun openInStremio(item: WatchItem) {
        val imdb = item.imdb
        val uri = when {
            imdb == null -> null
            item.isMovie -> "stremio:///detail/movie/$imdb/$imdb"
            else -> "stremio:///detail/series/$imdb/$imdb:${item.season}:${item.episode}"
        }
        val i = uri?.let { Intent(Intent.ACTION_VIEW, Uri.parse(it)).setPackage(STREMIO_PKG).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
        if (i == null || !start(i)) {
            context.packageManager.getLeanbackLaunchIntentForPackage(STREMIO_PKG)?.let {
                start(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }
        }
    }

    /** Opens the item straight into Nuvio's stream picker, the same way Nuvio's own Watch Next cards do. */
    private fun openInNuvio(item: WatchItem) {
        val app = nuvioApp()
        val pkg = app?.pkg ?: NUVIO
        // Nuvio's MainActivity takes the extras; a fork keeps its class name under its new package.
        if (!startNuvio(item, pkg, "$NUVIO.MainActivity") && (app == null || !startNuvio(item, pkg, app.activity))) {
            context.packageManager.getLeanbackLaunchIntentForPackage(pkg)?.let {
                start(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }
        }
    }

    private fun startNuvio(item: WatchItem, pkg: String, activity: String): Boolean {
        val i = Intent(Intent.ACTION_MAIN)
            .setClassName(pkg, activity)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val imdb = item.imdb
        if (imdb != null) {
            i.putExtra("contentId", imdb)
            i.putExtra("contentType", if (item.isMovie) "movie" else "series")
            i.putExtra("launchMode", "stream")
            i.putExtra("videoId", if (item.isMovie) imdb else "$imdb:${item.season}:${item.episode}")
            i.putExtra("name", item.title)
            if (!item.isMovie) {
                i.putExtra("season", item.season)
                i.putExtra("episode", item.episode)
                item.episodeTitle?.let { i.putExtra("episodeTitle", it) }
            }
            item.poster?.let { i.putExtra("poster", it) }
            item.thumb?.let { i.putExtra("backdrop", it) }
            item.logo?.let { i.putExtra("logo", it) }
        }
        return start(i)
    }

    private fun start(intent: Intent): Boolean = try {
        context.startActivity(intent); true
    } catch (e: ActivityNotFoundException) {
        false
    } catch (e: SecurityException) {
        false
    }

    companion object {
        const val NUVIO = "com.nuvio.tv"
        const val NUVIO_PKG = NUVIO
        const val STREMIO_PKG = "com.stremio.one"
        val DEFAULT_PINS = listOf(
            "io.gh.reisxd.tizentube.cobalt",
            NUVIO,
            "com.spotify.tv.android",
        )
    }
}
