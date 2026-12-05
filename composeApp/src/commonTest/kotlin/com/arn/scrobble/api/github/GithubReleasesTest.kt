package com.arn.scrobble.api.github

import kotlin.test.Test
import kotlin.test.assertEquals

class GithubReleasesTest {
    @Test
    fun forkMacosReleaseTagKeepsTheApplicationVersion() {
        val release = GithubReleases(
            tag_name = "447-macos",
            name = "Pano Scrobbler 4.47 macOS community build",
            body = "",
            published_at = "2026-11-29T00:00:00Z",
            html_url = "https://github.com/a23bc/pano-scrobbler-macos/releases/tag/447-macos",
            assets = emptyList(),
        )

        assertEquals(447, release.versionCode)
    }

    @Test
    fun regularUpstreamVersionTagsStillParse() {
        val release = GithubReleases(
            tag_name = "447",
            name = "4.47",
            body = "",
            published_at = "2026-10-06T00:00:00Z",
            html_url = "https://github.com/kawaiiDango/pano-scrobbler/releases/tag/447",
            assets = emptyList(),
        )

        assertEquals(447, release.versionCode)
    }
}
