package dev.veil.launcher.ui

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Test

class HomeFocusPlanTest {

    @Test fun restoresLastFocusedItemWhenStillAttached() = runBlocking {
        val log = mutableListOf<String>()
        val target = HomeFocusPlan.restoreHomeFocus(
            lastFocusKey = "app:com.example.tv",
            tryFocus = { key ->
                log += "focus:$key"
                key == "app:com.example.tv"
            },
            scrollAppsToStart = { log += "scroll:apps" },
            scrollContinueToStart = { log += "scroll:continue" },
            waitForFrame = { log += "frame" },
        )
        assertEquals(HomeFocusPlan.Target.LAST, target)
        assertEquals(listOf("focus:app:com.example.tv"), log)
    }

    @Test fun scrollsAppsRowToZeroWhenLastAndFirstAppAreDetached() = runBlocking {
        var appsScrolled = false
        val log = mutableListOf<String>()
        val target = HomeFocusPlan.restoreHomeFocus(
            lastFocusKey = "cw:finished-episode",
            tryFocus = { key ->
                log += "focus:$key"
                key == HomeFocusPlan.KEY_FIRST_APP && appsScrolled
            },
            scrollAppsToStart = {
                appsScrolled = true
                log += "scroll:apps"
            },
            scrollContinueToStart = { log += "scroll:continue" },
            waitForFrame = { log += "frame" },
        )
        assertEquals(HomeFocusPlan.Target.APP_FIRST_AFTER_SCROLL, target)
        assertEquals(
            listOf(
                "focus:cw:finished-episode",
                "focus:${HomeFocusPlan.KEY_FIRST_APP}",
                "scroll:apps",
                "frame",
                "focus:${HomeFocusPlan.KEY_FIRST_APP}",
            ),
            log,
        )
    }

    @Test fun fallsBackToContinueRowAndScrollsWhenAppsRowUnavailable() = runBlocking {
        var continueScrolled = false
        val log = mutableListOf<String>()
        val target = HomeFocusPlan.restoreHomeFocus(
            lastFocusKey = null,
            tryFocus = { key ->
                log += "focus:$key"
                key == HomeFocusPlan.KEY_FIRST_CONTINUE && continueScrolled
            },
            scrollAppsToStart = { log += "scroll:apps" },
            scrollContinueToStart = {
                continueScrolled = true
                log += "scroll:continue"
            },
            waitForFrame = { log += "frame" },
        )
        assertEquals(HomeFocusPlan.Target.CONTINUE_FIRST_AFTER_SCROLL, target)
        assertEquals(
            listOf(
                "focus:${HomeFocusPlan.KEY_FIRST_APP}",
                "scroll:apps",
                "frame",
                "focus:${HomeFocusPlan.KEY_FIRST_APP}",
                "focus:${HomeFocusPlan.KEY_FIRST_CONTINUE}",
                "scroll:continue",
                "frame",
                "focus:${HomeFocusPlan.KEY_FIRST_CONTINUE}",
            ),
            log,
        )
    }

    @Test fun wordmarkBackPolicyClosesMenuOrReturnsHomeOrPassesThroughOnSubScreens() {
        assertEquals(
            VeilMenuPolicy.WordmarkBackAction.CLOSE_MENU,
            VeilMenuPolicy.onWordmarkBack(menuOpen = true, onHomeScreen = true),
        )
        assertEquals(
            VeilMenuPolicy.WordmarkBackAction.CLOSE_MENU,
            VeilMenuPolicy.onWordmarkBack(menuOpen = true, onHomeScreen = false),
        )
        assertEquals(
            VeilMenuPolicy.WordmarkBackAction.FOCUS_HOME,
            VeilMenuPolicy.onWordmarkBack(menuOpen = false, onHomeScreen = true),
        )
        assertEquals(
            VeilMenuPolicy.WordmarkBackAction.PASS_THROUGH,
            VeilMenuPolicy.onWordmarkBack(menuOpen = false, onHomeScreen = false),
        )
    }

    @Test fun panelBackPolicyFocusesHomeOnHomeAndWordmarkOnSubScreens() {
        assertEquals(
            VeilMenuPolicy.PanelBackAction.CLOSE_AND_FOCUS_HOME,
            VeilMenuPolicy.onPanelBack(onHomeScreen = true),
        )
        assertEquals(
            VeilMenuPolicy.PanelBackAction.CLOSE_AND_FOCUS_WORDMARK,
            VeilMenuPolicy.onPanelBack(onHomeScreen = false),
        )
    }
}
