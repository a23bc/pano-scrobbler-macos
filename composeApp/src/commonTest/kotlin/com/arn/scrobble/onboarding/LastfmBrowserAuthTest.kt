package com.arn.scrobble.onboarding

import com.arn.scrobble.api.AccountType
import com.arn.scrobble.api.lastfm.ApiException
import io.ktor.http.Url
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.util.concurrent.TimeoutException
import kotlin.coroutines.cancellation.CancellationException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertIs
import kotlin.test.assertSame
import kotlin.test.assertTrue

class LastfmBrowserAuthTest {
    @Test
    fun authorizationUrlsUseTokensWithoutCallbacks() {
        for ((type, host, path) in listOf(
            Triple(AccountType.LASTFM, "www.last.fm", "/api/auth"),
            Triple(AccountType.LIBREFM, "libre.fm", "/api/auth/"),
        )) {
            val url = Url(lastfmBrowserAuthUrl(type, "api+ key", "token+/= value"))
            assertEquals("https", url.protocol.name)
            assertEquals(host, url.host)
            assertEquals(path, url.encodedPath)
            assertEquals(setOf("api_key", "token"), url.parameters.names())
            assertEquals("api+ key", url.parameters["api_key"])
            assertEquals("token+/= value", url.parameters["token"])
        }
    }

    @Test
    fun approvalAfterTwoMinutesStillCompletes() = runTest {
        var attempts = 0
        val result = awaitLastfmAuthorization {
            attempts++
            if (attempts == 21) Result.success(Unit)
            else Result.failure(ApiException(14, "Unauthorized Token"))
        }
        assertTrue(result.isSuccess)
        assertEquals(21, attempts)
        assertEquals(160_000L, currentTime)
    }

    @Test
    fun transientNetworkAndServiceFailuresDoNotAbandonAuthorization() = runTest {
        val errors = listOf(
            SocketTimeoutException("Temporary timeout"),
            UnknownHostException("Temporary DNS failure"),
            ApiException(16, "Temporarily unavailable"),
            ApiException(503, "Service unavailable"),
        )
        var attempts = 0
        val result = awaitLastfmAuthorization {
            val error = errors.getOrNull(attempts++)
            if (error == null) Result.success(Unit) else Result.failure(error)
        }
        assertTrue(result.isSuccess)
        assertEquals(5, attempts)
    }

    @Test
    fun blockedOrInvalidRequestsFailImmediately() = runTest {
        for (code in listOf(4, 6, 10, 15, 26, 403)) {
            val error = ApiException(code, "Request rejected")
            var attempts = 0
            val result = awaitLastfmAuthorization {
                attempts++
                Result.failure(error)
            }
            assertSame(error, result.exceptionOrNull())
            assertEquals(1, attempts)
            assertEquals(0L, currentTime)
        }
    }

    @Test
    fun waitingForApprovalAlwaysEndsAtTheDeadline() = runTest {
        var attempts = 0
        val result = awaitLastfmAuthorization {
            attempts++
            Result.failure(ApiException(14, "Unauthorized Token"))
        }
        assertIs<TimeoutException>(result.exceptionOrNull())
        assertEquals(300_000L, currentTime)
        assertTrue(attempts > 1)
    }

    @Test
    fun deadlineAlsoCancelsAStalledRequest() = runTest {
        val result = awaitLastfmAuthorization(timeoutMillis = 1_000L) {
            delay(60_000L)
            Result.success(Unit)
        }
        assertIs<TimeoutException>(result.exceptionOrNull())
        assertEquals(1_000L, currentTime)
    }

    @Test
    fun leavingTheScreenStopsFurtherRequests() = runTest {
        var attempts = 0
        val login = async {
            awaitLastfmAuthorization {
                attempts++
                Result.failure(ApiException(14, "Unauthorized Token"))
            }
        }
        runCurrent()
        assertEquals(1, attempts)
        login.cancelAndJoin()
        advanceTimeBy(300_000L)
        assertTrue(login.isCancelled)
        assertEquals(1, attempts)
    }

    @Test
    fun cancellationWrappedInAResultIsPropagated() = runTest {
        assertFailsWith<CancellationException> {
            awaitLastfmAuthorization {
                Result.failure(CancellationException("Screen closed"))
            }
        }
    }
}
