package com.arn.scrobble.api.lastfm

import com.arn.scrobble.BuildKonfig
import com.arn.scrobble.utils.Stuff

internal object LibrefmCredentials {
    val apiKey = Stuff.xorWithKey(BuildKonfig.LIBREFM_KEY, BuildKonfig.APP_ID)
    val apiSecret = Stuff.xorWithKey(BuildKonfig.LIBREFM_SECRET, BuildKonfig.APP_ID)
    val isConfigured: Boolean get() = apiKey.length == 32 && apiSecret.isNotBlank()
}
