package com.arn.scrobble.onboarding

import com.arn.scrobble.api.AccountType
import com.arn.scrobble.navigation.PanoRoute
import com.arn.scrobble.utils.Stuff
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs

class DesktopBrowserAuthTest {
    @Test
    fun lastfmAndLibrefmUseSystemBrowserAuthorization() {
        val lastfm = assertIs<PanoRoute.OobLastfmLibreFmAuth>(
            LoginDestinations.route(AccountType.LASTFM)
        )
        assertEquals(AccountType.LASTFM, lastfm.userAccountTemp.type)

        val librefm = assertIs<PanoRoute.OobLastfmLibreFmAuth>(
            LoginDestinations.route(AccountType.LIBREFM)
        )
        assertEquals(AccountType.LIBREFM, librefm.userAccountTemp.type)
        assertEquals(Stuff.LIBREFM_API_ROOT, librefm.userAccountTemp.apiRoot)
    }
}
