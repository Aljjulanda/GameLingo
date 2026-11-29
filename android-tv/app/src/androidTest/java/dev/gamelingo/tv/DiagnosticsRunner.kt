package dev.gamelingo.tv

import android.app.Activity
import android.app.Instrumentation
import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Bundle
import android.os.SystemClock
import org.json.JSONObject

/** Authored/unrun LAN iPhone -> production TV Receiver -> Canvas -> telemetry roundtrip.
 * Isolated pairing preferences. Canvas targets a fixed synthetic bitmap, not panel proof.
 * Requires a phone session offering diagnostics and a new fixture pairing code supplied locally.
 * Does not emit that code, credentials, game text or raw wire messages in instrumentation output. */
class DiagnosticsRunner : Instrumentation() {
    private var inputs = Bundle()
    override fun onCreate(arguments: Bundle?) { super.onCreate(arguments); inputs = arguments ?: Bundle(); start() }
    override fun onStart() {
        val output = Bundle()
        val previousDiagnosticID = SessionDiagnostics.currentSessionID
        var receiver: Receiver? = null
        var bitmap: Bitmap? = null
        var resultCode = Activity.RESULT_CANCELED
        val prefs = targetContext.getSharedPreferences("diagnostic_fixture_only",Context.MODE_PRIVATE)
        val isolated = object : ContextWrapper(targetContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                if (name == "overlay") prefs else super.getSharedPreferences(name,mode)
        }
        try {
            val host = requireNotNull(inputs.getString("host"))
            val code = requireNotNull(inputs.getString("code"))
            runOnMainSync {
                prefs.edit().clear().commit()
                bitmap = Bitmap.createBitmap(640,360,Bitmap.Config.ARGB_8888)
                val view = SubtitleCanvas(isolated) {}
                view.layout(0,0,640,360)
                receiver = Receiver(isolated,{ message -> view.message(message); view.draw(Canvas(bitmap!!)) },{})
                view.onRendered = { receiver?.acknowledge(it) }
                view.onRenderedTrace = { id,trace -> receiver?.acknowledge(id,trace) }
                receiver!!.start(host,code)
            }
            var correlated = false
            val deadline = SystemClock.elapsedRealtime()+20000
            while (!correlated && SystemClock.elapsedRealtime()<deadline) {
                runOnMainSync {
                    val id = SessionDiagnostics.currentSessionID
                    if (id.isNotEmpty() && id != previousDiagnosticID) {
                        val snapshot = SessionDiagnostics.snapshot(isolated,JSONObject().put("diagnostic_id",id).put("request_id",1).put("after",0))
                        if (receiver?.authenticated == true && snapshot != null) {
                            output.putString("correlation_session",id)
                            output.putInt("schema",snapshot.getInt("schema"))
                            output.putString("evidence","authenticated iPhone-TV fixture; bitmap draw is not panel visibility")
                            correlated = true
                        }
                    }
                }
                if (!correlated) SystemClock.sleep(100)
            }
            check(correlated) { "Correlated diagnostics unavailable" }
            // Allow the phone's existing heartbeat to collect the production snapshot.
            SystemClock.sleep(7000)
            resultCode = Activity.RESULT_OK
        } catch (_: Exception) { output.putString("failure","diagnostics_roundtrip_not_observed") }
        finally {
            runOnMainSync { receiver?.stop(); bitmap?.recycle(); prefs.edit().clear().commit() }
        }
        finish(resultCode,output)
    }
}
