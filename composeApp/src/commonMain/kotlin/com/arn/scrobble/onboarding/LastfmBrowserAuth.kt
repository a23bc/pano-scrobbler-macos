package com.arn.scrobble.onboarding

import com.arn.scrobble.api.AccountType
import com.arn.scrobble.api.lastfm.ApiException
import io.ktor.http.URLBuilder
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withTimeoutOrNull
import java.io.IOException
import java.util.concurrent.TimeoutException
import kotlin.coroutines.cancellation.CancellationException

internal fun lastfmBrowserAuthUrl(type: AccountType, apiKey: String, token: String): String {
    val authUrl = when (type) {
        AccountType.LASTFM -> "https://www.last.fm/api/auth"
        AccountType.LIBREFM -> "https://libre.fm/api/auth/"
        else -> error("Unsupported browser authentication service")
    }
    return URLBuilder(authUrl).apply {
        parameters.append("api_key", apiKey)
        parameters.append("token", token)
    }.buildString()
}

internal suspend fun awaitLastfmAuthorization(
    timeoutMillis: Long = 300_000L,
    retryDelayMillis: Long = 8_000L,
    authenticate: suspend () -> Result<Unit>,
): Result<Unit> {
    require(timeoutMillis > 0 && retryDelayMillis > 0)

    return withTimeoutOrNull(timeoutMillis) {
        var result = authenticate()
        while (true) {
            currentCoroutineContext().ensureActive()
            val error = result.exceptionOrNull()
            if (error is CancellationException) throw error

            val retry = when (error) {
                // 14 means the user has not yet approved access in the browser.
                is ApiException -> error.code in setOf(14, 16, 429, 500, 502, 503, 504)
                is IOException -> true
                else -> false
            }
            if (!retry) break

            delay(retryDelayMillis)
            result = authenticate()
        }
        result
    } ?: Result.failure(TimeoutException("Timed out waiting for authorization"))
}
