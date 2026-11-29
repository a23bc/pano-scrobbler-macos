package com.arn.scrobble

import androidx.sqlite.driver.bundled.BundledSQLiteDriver
import com.arn.scrobble.utils.DesktopStuff
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class MacosSqliteTest {
    @Test
    fun nativeDriverPersistsUnicodeAndBlobs() {
        if (!DesktopStuff.IS_MACOS) return
        val directory = Files.createTempDirectory("pano-sqlite-测试").toFile()
        try {
            val database = directory.resolve("音乐.sqlite").absolutePath
            val driver = BundledSQLiteDriver()
            driver.open(database).use { connection ->
                connection.prepare("CREATE TABLE sample(title TEXT, position INTEGER, art BLOB)").use {
                    it.step()
                }
                connection.prepare("INSERT INTO sample VALUES (?, ?, ?)").use {
                    it.bindText(1, "音乐 🎵")
                    it.bindLong(2, 123456789012L)
                    it.bindBlob(3, byteArrayOf(0, 1, -1))
                    it.step()
                }
            }
            driver.open(database).use { connection ->
                connection.prepare("SELECT title, position, art FROM sample").use {
                    assertTrue(it.step())
                    assertEquals("音乐 🎵", it.getText(0))
                    assertEquals(123456789012L, it.getLong(1))
                    assertContentEquals(byteArrayOf(0, 1, -1), it.getBlob(2))
                }
            }
        } finally {
            directory.deleteRecursively()
        }
    }
}
