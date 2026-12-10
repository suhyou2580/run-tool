package com.vincenthzr.locationspoofer.data.model

import org.junit.Assert.assertEquals
import org.junit.Test

class ReleaseNotesTest {

    @Test
    fun `去掉切换语言的行`() {
        val body = "# LocationSpoofer v4.0.1\r\n\r\n> Google Maps works out of the box\r\n\r\n" +
            "[简体中文 →](https://github.com/liliwiki/LocationSpoofer/blob/main/docs/release-notes/v4.0.1.md)\r\n\r\n---\r\n"
        assertEquals("# LocationSpoofer v4.0.1\n\n> Google Maps works out of the box\n\n\n---", ReleaseNotes.stripLanguageLinks(body))
        assertEquals("- 谷歌地图", ReleaseNotes.stripLanguageLinks("[English →](v4.0.1-en.md)\n- 谷歌地图"))
    }

    @Test
    fun `正文里的普通链接不动`() {
        assertEquals("- 见 [English →](x) 说明", ReleaseNotes.stripLanguageLinks("- 见 [English →](x) 说明"))
    }

    @Test
    fun `中文说明的网址`() {
        assertEquals(
            "https://raw.githubusercontent.com/liliwiki/LocationSpoofer/main/docs/release-notes/v4.0.2.md",
            ReleaseNotes.chineseUrl("v4.0.2")
        )
    }
}
