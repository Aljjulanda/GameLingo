package dev.gamelingo.tv

import android.content.Context
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment

/** Authored, unrun: invoking the native test task compiles application sources. */
@RunWith(RobolectricTestRunner::class)
class SessionDiagnosticsTest {
    private val context: Context get() = RuntimeEnvironment.getApplication()
    private fun poll(id: String, after: Long = 0) = JSONObject().put("diagnostic_id",id).put("request_id",1).put("after",after)
    @Test fun boundedCorrelatedBatchesAndNewGeneration() {
        val id = java.util.UUID.randomUUID().toString()
        SessionDiagnostics.begin(id)
        repeat(2000) { SessionDiagnostics.event("receiver.accepted.subtitle_show", "fixture-$it") }
        val report = requireNotNull(SessionDiagnostics.snapshot(context,poll(id)))
        assertEquals(id,report.getString("diagnostic_id"))
        assertEquals(1,report.getInt("schema"))
        assertTrue(report.getLong("evicted") > 0)
        assertTrue(report.getJSONArray("events").length() <= 24)
        assertTrue(report.toString().toByteArray(Charsets.UTF_8).size <= SessionDiagnostics.RESPONSE_BYTES)
        assertTrue(report.getBoolean("truncated"))
        assertEquals(2000,report.getJSONObject("counters").getInt("receiver.accepted.subtitle_show"))
        SessionDiagnostics.begin(java.util.UUID.randomUUID().toString())
        assertNull(SessionDiagnostics.snapshot(context,poll(id)))
    }
    @Test fun noContentPayloadIsAcceptedByTelemetryAPI() {
        val id = java.util.UUID.randomUUID().toString()
        SessionDiagnostics.begin(id)
        SessionDiagnostics.event("subtitle.draw_callback","fixture",mapOf("token" to "SENSITIVE-FIXTURE","width" to "1920"))
        val text = requireNotNull(SessionDiagnostics.snapshot(context,poll(id))).toString()
        assertFalse(text.contains("SENSITIVE-FIXTURE")); assertFalse(text.contains("translated")); assertFalse(text.contains("token")); assertFalse(text.contains("pin"))
        assertTrue(ReceiverCapabilities.features.contains("diagnostics_v1"))
    }
}
