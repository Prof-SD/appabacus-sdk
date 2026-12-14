package xyz.appabacus

import org.json.JSONObject
import org.json.JSONArray
import java.io.File
import java.net.HttpURLConnection
import java.net.URI
import java.time.LocalDate
import java.time.ZoneOffset
import java.time.temporal.ChronoUnit
import java.util.UUID

/** Android 26+. Use one client per app and environment on a background dispatcher.
 * Pass a private file in context.noBackupFilesDir. No network or storage until enabled.
 */
class AppAbacus(
    private val endpoint: String,
    private val writeKey: String,
    private val file: File,
    private val release: String? = null,
    private val send: ((String) -> Int)? = null,
    private val date: () -> LocalDate = { LocalDate.now(ZoneOffset.UTC) },
    private val localDate: () -> LocalDate = { LocalDate.now() }
) {
    private var enabled = false
    init {
        val url = URI(endpoint).toURL()
        require((url.protocol == "https" || (url.protocol == "http" && url.host in setOf("localhost","127.0.0.1"))) &&
            url.userInfo == null && url.query == null && url.ref == null && writeKey.isNotBlank())
        require(release == null || release.matches(Regex("[a-zA-Z0-9][a-zA-Z0-9.+_() -]{0,47}")))
    }
    @Synchronized fun enable() { enabled = true }
    @Synchronized fun disable() {
        enabled = false
        for (f in listOf(file, File(file.path + ".tmp"))) check(!f.exists() || f.delete())
    }
    fun active() = record("\$active")
    fun track(code:String, properties: Map<String, Any?> = emptyMap()) = record(code,properties,"count")
    fun count(code:String, properties: Map<String, Any?> = emptyMap()) = track(code,properties)
    fun usageDay(code:String, goal:Int, properties: Map<String, Any?> = emptyMap()) = record(code,properties,"days",goal)
    fun increment(code:String, goal:Int, properties: Map<String, Any?> = emptyMap()) = record(code,properties,"increment",goal)
    fun reach(code:String, step:Int, goal:Int, properties:Map<String, Any?> = emptyMap()) = record(code,properties,"level",goal,step)
    fun flush() = record(null)

    private fun save(state:JSONObject) {
        file.parentFile?.mkdirs()
        val tmp = File(file.path + ".tmp")
        tmp.writeText(state.toString())
        check(tmp.renameTo(file)) { "Could not save analytics queue" }
    }
    private fun deliver(report:String): Int {
        send?.let { return it(report) }
        val http = URI(endpoint).toURL().openConnection() as HttpURLConnection
        return try {
            http.requestMethod = "POST"
            http.instanceFollowRedirects = false
            http.connectTimeout = 10000
            http.readTimeout = 12000
            http.doOutput = true
            http.setRequestProperty("X-Write-Key",writeKey)
            http.setRequestProperty("Content-Type","application/json")
            http.outputStream.use { it.write(report.toByteArray()) }
            http.responseCode
        } finally { http.disconnect() }
    }
    @Synchronized private fun record(code:String?, properties:Map<String, Any?> = emptyMap(),
          kind:String = "active", goal:Int=0, step:Int?=null) {
        if (!enabled) return
        val state = if (file.exists()) JSONObject(file.readText()) else JSONObject()
        val queue = state.optJSONArray("queue") ?: JSONArray().also { state.put("queue",it) }
        val today = date()
        val day = today.toString()
        if (code != null) {
            val id = UUID.randomUUID().toString()
            val report = JSONObject().put("sdk","kotlin/0.6.0").put("event",code).put("id",id).put("day",day)
            if (release != null) report.put("release",release)
            var changed = true
            if (kind == "active") {
                val last = state.optString("active","")
                changed = day > last
                if (changed) {
                    if (last.isEmpty()) {
                        state.put("first",day)
                        if (release != null) state.put("initialRelease", release)
                    }
                    val gap = if (last.isEmpty()) 30L else ChronoUnit.DAYS.between(LocalDate.parse(last),today).coerceAtMost(30)
                    report.put("gap",gap).put("first",last.isEmpty())
                    if (state.has("first")) {
                        val age = ChronoUnit.DAYS.between(LocalDate.parse(state.getString("first")),today)
                        if (age in listOf(1L,7L,30L)) {
                            report.put("retentionDay",age)
                            if (state.has("initialRelease")) report.put("initialRelease", state.getString("initialRelease"))
                        }
                        if (age >= 30) { state.remove("first"); state.remove("initialRelease") }
                    }
                    state.put("active",day)
                }
            } else {
                require(code.matches(Regex("[a-z][a-z0-9_]{0,47}")))
                report.put("dailyFirst",false)
                if (properties.isNotEmpty()) {
                    val obj = JSONObject()
                    properties.forEach { (k,v) -> obj.put(k, if (v == null) JSONObject.NULL else JSONObject.wrap(v)) }
                    report.put("properties",obj)
                }
                if (kind != "count") {
                    require(goal in 2..1000 && (step == null || step in 1..goal))
                    val p = state.optJSONObject("p:$code") ?: JSONObject()
                    val old = p.optInt("step",0)
                    val next = step ?: old+1
                    val local = localDate().toString()
                    changed = next > old && next <= goal && (kind != "days" || !p.has(local))
                    if (changed) {
                        if (kind == "days") p.put(local,true)
                        if (p.has("ticket")) report.put("previous",p.getString("ticket"))
                        report.put("value",next)
                        state.put("p:$code",p.put("step",next).put("ticket",id))
                    }
                }
            }
            if (changed) {
                require(report.toString().length <= 4096 && queue.length()<1000)
                queue.put(report)
                save(state)
            }
        }
        while(queue.length()>0) {
            val head = queue.getJSONObject(0)
            val event = head.getString("event")
            val sent = head.getString("day")
            if (head.has("dailyFirst")) head.put("dailyFirst",state.optString("d:$event","") < sent)
            val expired = sent < today.minusDays(30).toString()
            val status = if (expired) 410 else deliver(head.toString())
            val rejected = status in listOf(400,404,409,410)
            check(rejected || status in 200..299) { "Report queued for retry ($status)" }
            queue.remove(0)
            if (!rejected && head.optBoolean("dailyFirst")) state.put("d:$event",sent)
            if (rejected && head.has("value")) {
                state.remove("p:$event")
                for (i in queue.length()-1 downTo 0)
                    if (queue.getJSONObject(i).getString("event")==event) queue.remove(i)
            }
            save(state)
            check(!rejected || expired) { "Report rejected ($status)" }
        }
    }
}
