package com.vincenthzr.locationspoofer.data.model

data class GithubRelease(
    val versionName: String,
    val body: String,
    val downloadUrl: String?,
    val downloadUrl32Bit: String?,
    val publishedAt: String,
    val isPrerelease: Boolean
)

/**
 * 更新说明。Release 正文是英文（`docs/release-notes/<标签>-en.md`，由 `tools/release_notes.py` 生成），
 * 中文那份在仓库的 `docs/release-notes/<标签>.md`，中文界面时从 [chineseUrl] 下载。
 */
object ReleaseNotes {
    private const val NOTES = "https://raw.githubusercontent.com/liliwiki/LocationSpoofer/main/docs/release-notes"
    private val LANGUAGE_LINK = Regex("""^\[(English|简体中文|中文|中文版) →]\(.*\)$""")

    /** 仓库里 [tag] 的中文更新说明。 */
    fun chineseUrl(tag: String) = "$NOTES/$tag.md"

    /** 去掉 "[English →](…)" / "[简体中文 →](…)" 这类切换语言的行，App 里只显示一种语言。 */
    fun stripLanguageLinks(notes: String): String =
        notes.lines()
            .filterNot { LANGUAGE_LINK.matches(it.trim()) }
            .joinToString("\n")
            .trim()
}
