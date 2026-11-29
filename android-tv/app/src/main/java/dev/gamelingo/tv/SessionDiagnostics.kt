package dev.gamelingo.tv

import android.content.Context
import android.os.Build
import android.os.Process
import android.os.SystemClock
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/** Main-thread-owned, content-free telemetry. No timers, screenshots, jobs, disk or cloud. */
object SessionDiagnostics {
    const val EVENT_LIMIT = 256
    const val RESPONSE_BYTES = 12000
    private var session = ""
    val currentSessionID: String get() = session
    private val processID = UUID.randomUUID().toString()
    private var sequence = 0L
    private var evicted = 0L
    private var sampledOut = 0L
    private var counterKeyDrops = 0L
    private val events = java.util.ArrayDeque<JSONObject>()
    private val counters = linkedMapOf<String, Long>()
    private var cpuAt = 0L
    private var cpuTime = 0L
    fun begin(id: String) {
        if (id == session) return
        require(id.matches(Regex("[A-Za-z0-9-]{1,64}")))
        session = id; sequence = 0; evicted = 0; sampledOut = 0; counterKeyDrops = 0; events.clear(); counters.clear()
        cpuAt = SystemClock.elapsedRealtime(); cpuTime = Process.getElapsedCpuTime()
        event("session.begin")
    }
    fun event(stage: String, id: String = "", fields: Map<String, String> = emptyMap()) {
        if (session.isEmpty()) return
        if (!stage.matches(Regex("[a-zA-Z0-9_.]{1,80}"))) return
        if (stage !in counters && counters.size >= 64) { counterKeyDrops++; return }
        counters[stage] = (counters[stage] ?: 0L) + 1
        val count = counters[stage] ?: 0L
        // Source leases can arrive several times per second; preserve counters, sample details.
        if ((stage.endsWith("source_present") || stage == "canvas.message") && count != 1L && count % 16 != 0L) { sampledOut++; return }
        val detail = JSONObject()
        fields.entries.filter { it.key in listOf("width","height","items","page","pages","count","queue","active","wire_seq") && it.value.matches(Regex("[0-9.-]{1,30}")) }
            .take(6).forEach { detail.put(it.key, it.value) }
        val reference = if (id.matches(Regex("[a-zA-Z0-9_.-]{0,160}"))) id else "redacted"
        val value = JSONObject().put("seq", ++sequence).put("uptime_ms", SystemClock.elapsedRealtime())
            .put("stage", stage).put("id", reference).put("fields", detail)
        if (events.size >= EVENT_LIMIT) { events.removeFirst(); evicted++ }
        events.addLast(value)
    }
    fun snapshot(context: Context, request: JSONObject): JSONObject? {
        if (request.optString("diagnostic_id") != session || session.isEmpty()) return null
        val after = request.optLong("after", 0).coerceAtLeast(0)
        val now = SystemClock.elapsedRealtime()
        val cpu = Process.getElapsedCpuTime()
        val packageInfo = context.packageManager.getPackageInfo(context.packageName, 0)
        val memory = Runtime.getRuntime()
        val result = JSONObject().put("v", 1).put("type", "diagnostic_snapshot").put("schema", 1)
            .put("diagnostic_id", session).put("request_id", request.optLong("request_id"))
            .put("process_id", processID).put("uptime_ms", now).put("wall_ms", System.currentTimeMillis())
            .put("version", packageInfo.versionName ?: "unknown")
            .put("build", if (Build.VERSION.SDK_INT >= 28) packageInfo.longVersionCode else packageInfo.versionCode.toLong())
            .put("device", "${Build.MANUFACTURER} ${Build.MODEL}".take(120)).put("os", Build.VERSION.RELEASE)
            .put("source_commit", "unknown").put("capability_revision", ReceiverCapabilities.revision).put("features", JSONArray(ReceiverCapabilities.features)).put("evicted", evicted).put("last_seq", sequence)
            .put("first_retained_seq", events.peekFirst()?.optLong("seq") ?: sequence + 1)
            .put("sampled_out", sampledOut).put("counter_key_drops", counterKeyDrops)
            .put("java_heap_used_bytes", memory.totalMemory() - memory.freeMemory())
            .put("native_allocated_bytes", android.os.Debug.getNativeHeapAllocatedSize())
            .put("cpu_one_core_percent", if (now > cpuAt) (cpu - cpuTime) * 100.0 / (now - cpuAt) else JSONObject.NULL)
            .put("cpu_interval_ms", now - cpuAt)
            .put("resource_definition", "CPU process elapsed CPU/wall interval; heap/native allocation are not RSS; thermal/battery/RSS unavailable")
            .put("counters", JSONObject(counters.toMap()))
        cpuAt = now; cpuTime = cpu
        val batch = JSONArray()
        var next = after
        for (event in events) {
            if (event.optLong("seq") <= after) continue
            if (batch.length() >= 24 || result.toString().toByteArray(Charsets.UTF_8).size + batch.toString().toByteArray(Charsets.UTF_8).size + event.toString().toByteArray(Charsets.UTF_8).size > RESPONSE_BYTES - 512) break
            batch.put(event); next = event.optLong("seq")
        }
        return result.put("events", batch).put("next", next).put("truncated", next < sequence)
            .takeIf { it.toString().toByteArray(Charsets.UTF_8).size <= RESPONSE_BYTES }
    }
}
