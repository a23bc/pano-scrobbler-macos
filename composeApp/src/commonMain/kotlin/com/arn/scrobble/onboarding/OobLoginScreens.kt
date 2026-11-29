package com.arn.scrobble.onboarding

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.input.rememberTextFieldState
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularWavyProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.arn.scrobble.api.AccountType
import com.arn.scrobble.api.Requesters
import com.arn.scrobble.api.UserAccountTemp
import com.arn.scrobble.api.lastfm.ApiException
import com.arn.scrobble.api.lastfm.LibrefmCredentials
import com.arn.scrobble.api.pleroma.PleromaOauthClientCreds
import com.arn.scrobble.icons.Icons
import com.arn.scrobble.icons.OpenInBrowser
import com.arn.scrobble.ui.ButtonWithIcon
import com.arn.scrobble.ui.ErrorText
import com.arn.scrobble.ui.PanoOutlinedTextField
import com.arn.scrobble.ui.VerifyButton
import com.arn.scrobble.utils.PlatformStuff
import com.arn.scrobble.utils.redactedMessage
import org.jetbrains.compose.resources.stringResource
import pano_scrobbler.composeapp.generated.resources.Res
import pano_scrobbler.composeapp.generated.resources.browser_login_forbidden
import pano_scrobbler.composeapp.generated.resources.browser_login_timeout
import pano_scrobbler.composeapp.generated.resources.browser_login_wait
import pano_scrobbler.composeapp.generated.resources.open_in_browser
import pano_scrobbler.composeapp.generated.resources.pref_imexport_code
import pano_scrobbler.composeapp.generated.resources.retry
import java.util.concurrent.TimeoutException


@Composable
fun OobLastfmLibrefmLoginScreen(
    userAccountTemp: UserAccountTemp,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
    viewModel: LoginViewModel = viewModel { LoginViewModel() },
) {
    var browserException by remember { mutableStateOf<Throwable?>(null) }
    val tokenResult by viewModel.tokenResult.collectAsStateWithLifecycle()
    val loginResult by viewModel.browserLoginResult.collectAsStateWithLifecycle()
    val token = tokenResult?.getOrNull()
    val exception = tokenResult?.exceptionOrNull() ?: loginResult?.exceptionOrNull() ?: browserException
    val apiKey = if (userAccountTemp.type == AccountType.LASTFM)
        Requesters.lastfmUnauthedRequester.apiKey
    else
        LibrefmCredentials.apiKey

    val apiSecret = if (userAccountTemp.type == AccountType.LASTFM)
        Requesters.lastfmUnauthedRequester.apiSecret
    else
        LibrefmCredentials.apiSecret
    val url = remember(token, apiKey, userAccountTemp.type) {
        token?.let { lastfmBrowserAuthUrl(userAccountTemp.type, apiKey, it) }
    }
    var browserOpened by rememberSaveable { mutableStateOf(false) }
    val openBrowser: () -> Unit = {
        if (url != null) {
            browserException = try {
                PlatformStuff.openInBrowser(url)
                null
            } catch (e: Exception) {
                e
            }
        }
    }

    LaunchedEffect(Unit) {
        viewModel.fetchToken(
            userAccountTemp,
            apiKey,
            apiSecret
        )
    }

    LaunchedEffect(loginResult) {
        if (loginResult?.isSuccess == true) onBack()
    }

    LaunchedEffect(url) {
        if (url != null && token != null) {
            if (!browserOpened) {
                browserOpened = true
                if (!PlatformStuff.isTv) openBrowser()
            }

            viewModel.lastfmOobLogin(userAccountTemp, token)
        }
    }

    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(16.dp),
        modifier = modifier
    ) {
        if (PlatformStuff.isTv && url != null) {
            QrCodeCanvas(
                url = url,
                modifier = Modifier.weight(0.8f),
            )
        }

        if (url != null && !PlatformStuff.isTv && loginResult?.isFailure != true) {
            if (exception == null) Text(stringResource(Res.string.browser_login_wait))
            ButtonWithIcon(
                onClick = openBrowser,
                icon = Icons.OpenInBrowser,
                text = stringResource(Res.string.open_in_browser),
            )
        }

        if (exception != null) {
            val errorMessage = when {
                exception is ApiException && exception.code == 403 ->
                    stringResource(Res.string.browser_login_forbidden)
                exception is TimeoutException -> stringResource(Res.string.browser_login_timeout)
                else -> exception.redactedMessage
            }
            ErrorText(errorMessage)

            OutlinedButton(
                shapes = ButtonDefaults.shapes(),
                onClick = {
                    browserException = null
                    browserOpened = false
                    viewModel.fetchToken(userAccountTemp, apiKey, apiSecret, forceRefresh = true)
                }
            ) {
                Text(stringResource(Res.string.retry))
            }
        } else
            CircularWavyProgressIndicator()
    }
}

@Composable
fun OobPleromaLoginScreen(
    url: String,
    userAccountTemp: UserAccountTemp,
    pleromaCreds: PleromaOauthClientCreds,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
    viewModel: LoginViewModel = viewModel { LoginViewModel() },
) {
    val code = rememberTextFieldState()
    val result by viewModel.result.collectAsStateWithLifecycle(null)
    val onSubmit = {
        viewModel.pleromaLogin(userAccountTemp, pleromaCreds, code.text.toString())
    }

    LaunchedEffect(Unit) {
        PlatformStuff.openInBrowser(url)
    }

    Column(
        verticalArrangement = Arrangement.spacedBy(16.dp),
        modifier = modifier
    ) {
        PanoOutlinedTextField(
            code,
            singleLine = true,
            label = { Text(stringResource(Res.string.pref_imexport_code)) },
            keyboardOptions = KeyboardOptions(
                keyboardType = KeyboardType.Text,
                capitalization = KeyboardCapitalization.None,
                imeAction = ImeAction.Done
            ),
            onKeyboardAction = { performDefaultAction ->
                onSubmit()
                performDefaultAction()
            },
            modifier = Modifier.fillMaxWidth(),
        )

        VerifyButton(
            onDone = onBack,
            doStuff = onSubmit,
            result = result
        )
    }
}
