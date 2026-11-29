package com.arn.scrobble.api

import kotlinx.serialization.json.Json
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class ApiErrorDeserializerTest {
    private val json = Json { ignoreUnknownKeys = true }

    @Test
    fun recognizesLastfmErrorEnvelope() {
        val response = json.parseToJsonElement(
            """{"message":"Invalid API key","error":10}"""
        ).toApiErrorResponseOrNull(json)

        assertEquals(ApiErrorResponse(10, "Invalid API key"), response)
    }

    @Test
    fun recognizesNestedGnuFmErrorEnvelope() {
        val response = json.parseToJsonElement(
            """{"error":{"#text":"Invalid resource specified","code":"7"}}"""
        ).toApiErrorResponseOrNull(json)

        assertEquals(ApiErrorResponse(7, "Invalid resource specified"), response)
    }

    @Test
    fun leavesUnexpectedSuccessResponseForOriginalDecoder() {
        val response = json.parseToJsonElement(
            """{"recenttracks":{"track":[]}}"""
        ).toApiErrorResponseOrNull(json)

        assertNull(response)
    }

    @Test
    fun ignoresMalformedErrorEnvelope() {
        val response = json.parseToJsonElement(
            """{"error":null}"""
        ).toApiErrorResponseOrNull(json)

        assertNull(response)
    }
}
