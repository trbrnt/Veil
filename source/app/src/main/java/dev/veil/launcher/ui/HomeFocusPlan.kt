package dev.veil.launcher.ui

/**
 * Pure focus-recovery and Veil-menu Back policy, kept free of Android/Compose framework types so unit
 * tests run directly on the JVM.
 */
internal object HomeFocusPlan {
    const val KEY_FIRST_APP = "__first_app__"
    const val KEY_FIRST_CONTINUE = "__first_continue__"

    enum class Target {
        LAST,
        APP_FIRST,
        APP_FIRST_AFTER_SCROLL,
        CONTINUE_FIRST,
        CONTINUE_FIRST_AFTER_SCROLL,
        NONE,
    }

    /**
     * Moves focus back to the Home page without silently stranding focus on the top bar:
     * 1) last focused Home item (if still composed),
     * 2) first pinned app / All apps pill (scrolling the apps row to 0 if item 0 was recycled),
     * 3) first Continue Watching card (scrolling that row to 0 if needed).
     */
    suspend fun restoreHomeFocus(
        lastFocusKey: String?,
        tryFocus: (String) -> Boolean,
        scrollAppsToStart: suspend () -> Unit,
        scrollContinueToStart: suspend () -> Unit,
        waitForFrame: suspend () -> Unit,
    ): Target {
        if (lastFocusKey != null && tryFocus(lastFocusKey)) return Target.LAST
        if (tryFocus(KEY_FIRST_APP)) return Target.APP_FIRST
        scrollAppsToStart()
        waitForFrame()
        if (tryFocus(KEY_FIRST_APP)) return Target.APP_FIRST_AFTER_SCROLL
        if (tryFocus(KEY_FIRST_CONTINUE)) return Target.CONTINUE_FIRST
        scrollContinueToStart()
        waitForFrame()
        if (tryFocus(KEY_FIRST_CONTINUE)) return Target.CONTINUE_FIRST_AFTER_SCROLL
        return Target.NONE
    }
}

internal object VeilMenuPolicy {
    enum class WordmarkBackAction {
        CLOSE_MENU,
        FOCUS_HOME,
        PASS_THROUGH,
    }

    enum class PanelBackAction {
        CLOSE_AND_FOCUS_HOME,
        CLOSE_AND_FOCUS_WORDMARK,
    }

    fun onWordmarkBack(menuOpen: Boolean, onHomeScreen: Boolean): WordmarkBackAction = when {
        menuOpen -> WordmarkBackAction.CLOSE_MENU
        onHomeScreen -> WordmarkBackAction.FOCUS_HOME
        else -> WordmarkBackAction.PASS_THROUGH
    }

    fun onPanelBack(onHomeScreen: Boolean): PanelBackAction =
        if (onHomeScreen) PanelBackAction.CLOSE_AND_FOCUS_HOME
        else PanelBackAction.CLOSE_AND_FOCUS_WORDMARK
}
