package com.arn.scrobble.updates

import co.touchlab.kermit.Logger
import com.arn.scrobble.api.github.GithubReleases
import com.arn.scrobble.utils.DesktopStuff
import java.io.File
import kotlin.system.exitProcess

actual suspend fun doAfterUpdateCheck(releases: GithubReleases): UpdateAction? {
    val updateFile = AutoUpdater.update(releases) ?: return null

    return UpdateAction(
        urlOrFilePath = updateFile.absolutePath,
        version = releases.versionCode.let { "${it / 100}.${it % 100}" },
        changelog = releases.body,
    )
}

actual fun runUpdateAction(updateAction: UpdateAction) {
    try {
        if (DesktopStuff.IS_MACOS) {
            // Finder mounts the verified disk image; the user replaces the app after quitting.
            ProcessBuilder("/usr/bin/open", updateAction.urlOrFilePath).start()
            return
        }
        if (DesktopStuff.IS_WINDOWS) {
            ProcessBuilder(updateAction.urlOrFilePath)
                .start()
        } else if (DesktopStuff.IS_LINUX) {
            val relauncher = File(DesktopStuff.execDirPath, "relaunch.sh").absolutePath
            ProcessBuilder(relauncher, updateAction.urlOrFilePath)
                .inheritIO()
                .start()
        }
    } catch (e: Exception) {
        Logger.e(e) { "Failed to relaunch after update" }
    }

    exitProcess(0)
}
