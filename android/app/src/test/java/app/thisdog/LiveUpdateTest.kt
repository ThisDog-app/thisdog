package app.thisdog

import android.os.Build
import app.thisdog.gassi.WalkService
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Live-Updates erst ab Android 16.1: Auf 16.0 stürzte „Runde starten“ sonst ab (setRequestPromotedOngoing fehlt dort). */
class LiveUpdateTest {
    @Test fun onlyFrom36Point1() {
        assertFalse(WalkService.supportsLiveUpdate(35, 0))
        assertFalse(WalkService.supportsLiveUpdate(36, Build.VERSION_CODES_FULL.BAKLAVA))
        assertTrue(WalkService.supportsLiveUpdate(36, Build.VERSION_CODES_FULL.BAKLAVA_1))
        assertTrue(WalkService.supportsLiveUpdate(37, 0))
    }
}
