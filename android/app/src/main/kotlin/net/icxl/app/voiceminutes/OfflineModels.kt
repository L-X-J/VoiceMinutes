package net.icxl.app.voiceminutes

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Build
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID

internal class OfflineModelRecord(val spec: OfflineModelFile) {
    var source = if (spec.primary.isEmpty()) "fallback" else "primary"
    var retry = 0
    var retryAt = 0L
    var etag = ""
    var modified = ""
    var verified = false

    val validator get() = OfflineModelPolicy.strongEtag(etag) ?: modified.takeIf { it.isNotBlank() }

    private fun canResume(partialBytes: Long) = partialBytes in 1..spec.bytes && validator != null

    // A complete .part is verified locally before any GET, even without an
    // If-Range validator. Never credit two copies of the same package.
    fun retainedBytes(archiveBytes: Long, partialBytes: Long): Long = when {
        archiveBytes == spec.bytes || partialBytes == spec.bytes -> spec.bytes
        canResume(partialBytes) -> partialBytes
        else -> 0L
    }

    fun forRetry(partialBytes: Long) = OfflineModelRecord(spec).also { fresh ->
        fresh.verified = verified
        // Keep the previous origin only when a partial can actually resume.
        if (canResume(partialBytes)) {
            fresh.source = source
            fresh.etag = etag
            fresh.modified = modified
        }
    }
}

internal class OfflineModelTask(
    var token: String,
    val version: String,
    var cellular: Boolean,
    val files: List<OfflineModelRecord>,
) {
    var state = "queued"
    var file = files.firstOrNull()?.spec?.id ?: ""
    var error: String? = null
    var installation = ""
    var installationProgress = 0.0
    var updated = System.currentTimeMillis()
    fun transferring() = state in setOf("queued", "waitingWifi", "waitingNetwork", "downloading", "retrying", "switching", "verifying")
}

/** The durable task contains no meeting, audio, or transcription identifiers. */
internal class OfflineModels private constructor(val context: Context) {
    private val preferences = context.getSharedPreferences("offline_models", Context.MODE_PRIVATE)
    private var task: OfflineModelTask? = load()
    private var transfer: OfflineModelTransfer? = null
    private var open = false

    companion object {
        @Volatile private var instance: OfflineModels? = null
        fun get(context: Context): OfflineModels = instance ?: synchronized(this) {
            instance ?: OfflineModels(context.applicationContext).also { instance = it }
        }
    }

    init {
        // Task Manager may kill the process without calling JobService.onStopJob.
        // Do not let a surviving WorkManager record revive an explicitly stopped app.
        val current = task
        if (Build.VERSION.SDK_INT >= 30 && current?.transferring() == true) {
            val stopped = runCatching {
                context.getSystemService(ActivityManager::class.java)
                    .getHistoricalProcessExitReasons(null, 0, 1).firstOrNull()
            }.getOrNull()
            if (stopped?.reason == ApplicationExitInfo.REASON_USER_REQUESTED && stopped.timestamp > current.updated) {
                current.token = UUID.randomUUID().toString()
                current.state = "cancelled"
                current.cellular = false
                current.error = "下载已停止，请重新开始"
                persist()
            }
        }
    }

    fun directory(version: String) = File(context.filesDir, "offline-asr/$version/downloads")
    fun archive(task: OfflineModelTask, file: OfflineModelRecord) = File(directory(task.version), "${file.spec.id}.tar.bz2")
    fun partial(task: OfflineModelTask, file: OfflineModelRecord) = File(directory(task.version), "${file.spec.id}.tar.bz2.part")

    @Synchronized fun markOpen() { open = true }

    @Synchronized fun snapshot(consumeOpen: Boolean = true): Map<String, Any?> {
        val current = task
        var state = current?.state ?: "idle"
        if (current?.transferring() == true && state in setOf("queued", "waitingWifi", "waitingNetwork", "downloading")) {
            if (OfflineModelNetworks.choose(context, current.cellular) == null) {
                state = if (current.cellular) "waitingNetwork" else "waitingWifi"
            }
        }
        val result = linkedMapOf<String, Any?>(
            "version" to (current?.version ?: ""), "state" to state,
            "bytes" to (current?.takeUnless { it.state == "idle" }?.let { bytes(it) } ?: 0L),
            "file" to (current?.file ?: ""),
            "source" to (current?.files?.firstOrNull { it.spec.id == current.file }?.source ?: "primary"),
            "retry" to (current?.files?.firstOrNull { it.spec.id == current.file }?.retry ?: 0),
            "cellular" to (current?.cellular ?: false),
            "freeBytes" to context.filesDir.usableSpace,
        )
        if (current != null && !current.transferring()) result["retainedBytes"] = retainedBytes(current)
        current?.error?.let { result["error"] = it }
        if (open) {
            result["open"] = true
            if (consumeOpen) open = false
        }
        return result
    }

    @Synchronized fun start(arguments: Map<*, *>, visible: Boolean): Map<String, Any?> {
        task?.takeIf { it.transferring() || it.state == "downloaded" }?.let {
            // Reattach only; this must never create a second writer.
            return snapshot(false)
        }
        val version = arguments["version"] as? String ?: throw IllegalArgumentException("缺少模型版本")
        val files = (arguments["files"] as? List<*>)?.map { raw ->
            val file = raw as? Map<*, *> ?: throw IllegalArgumentException("模型清单无效")
            OfflineModelFile(
                file["id"] as? String ?: "", (file["bytes"] as? Number)?.toLong() ?: 0,
                (file["sha256"] as? String ?: "").lowercase(),
                file["primary"] as? String ?: "", file["fallback"] as? String ?: "",
            )
        } ?: throw IllegalArgumentException("缺少模型清单")
        OfflineModelPolicy.validate(version, files)
        if (!visible) throw IllegalStateException("请返回应用后开始下载")
        transfer?.stop()
        OfflineModelScheduling.cancel(context)
        val previous = task?.takeIf { it.version == version }
        task = OfflineModelTask(UUID.randomUUID().toString(), version, arguments["cellular"] == true,
            files.map { spec ->
                previous?.files?.firstOrNull { it.spec == spec }?.let { old ->
                    old.forRetry(partial(previous, old).length())
                } ?: OfflineModelRecord(spec)
            })
        persist()
        schedule(visible)
        return snapshot(false)
    }

    @Synchronized fun allowCellular(visible: Boolean): Map<String, Any?> {
        val current = task ?: return snapshot(false)
        if (!current.transferring() || current.cellular) return snapshot(false)
        if (!visible) throw IllegalStateException("请返回应用后允许移动网络")
        transfer?.stop()
        OfflineModelScheduling.cancel(context)
        current.token = UUID.randomUUID().toString()
        current.cellular = true
        current.state = "queued"
        persist()
        schedule(visible)
        return snapshot(false)
    }

    @Synchronized private fun schedule(visible: Boolean) {
        val current = task ?: return
        try {
            OfflineModelScheduling.schedule(context, current, visible)
        } catch (_: Exception) {
            current.state = "failed"
            current.cellular = false
            current.error = "系统未能开始下载，请返回应用重试"
            persist()
        }
    }

    @Synchronized fun cancel(expectedToken: String? = null): Map<String, Any?> {
        val current = task ?: return snapshot(false)
        if (expectedToken != null && current.token != expectedToken) return snapshot(false)
        current.token = UUID.randomUUID().toString()
        current.state = "cancelled"
        current.cellular = false
        current.error = null
        transfer?.stop()
        OfflineModelScheduling.cancel(context)
        persist()
        OfflineModelNotifications.clear(context)
        return snapshot(false)
    }

    @Synchronized fun installation(arguments: Map<*, *>) {
        val current = task ?: return
        if (arguments["version"] != current.version || current.state != "downloaded") return
        val state = arguments["state"] as? String ?: return
        val progress = ((arguments["progress"] as? Number)?.toDouble() ?: 0.0).let {
            if (it.isFinite()) it.coerceIn(0.0, 1.0) else 0.0
        }
        when (state) {
            "extracting", "checking" -> {
                // Ignore delayed extraction callbacks once final checks have begun.
                if (current.installation == "checking" && state == "extracting") return
                if (current.installation == state && progress < current.installationProgress) return
                current.installation = state
                current.installationProgress = progress
                persist()
                OfflineModelNotifications.show(context, current, bytes(current))
            }
            "ready", "failed" -> {
                current.token = UUID.randomUUID().toString()
                current.state = "idle"
                current.cellular = false
                current.error = null
                current.installation = ""
                transfer?.stop()
                OfflineModelScheduling.cancel(context)
                persist()
                OfflineModelNotifications.clear(context)
            }
        }
    }

    @Synchronized fun current(token: String): OfflineModelTask? = task?.takeIf { it.token == token && it.transferring() }

    @Synchronized fun attach(token: String, runner: OfflineModelTransfer): OfflineModelTask? {
        val current = current(token) ?: return null
        transfer = runner
        return current
    }

    @Synchronized fun update(token: String, change: (OfflineModelTask) -> Unit): Boolean {
        val current = current(token) ?: return false
        change(current)
        persist()
        OfflineModelNotifications.show(context, current, bytes(current))
        return true
    }

    @Synchronized fun stopped(token: String, user: Boolean): Boolean {
        val current = current(token) ?: return false
        transfer?.takeIf { it.token == token }?.stop()
        if (user) {
            current.token = UUID.randomUUID().toString()
            current.state = "cancelled"
            current.cellular = false
        } else {
            current.state = if (OfflineModelNetworks.choose(context, current.cellular) == null)
                (if (current.cellular) "waitingNetwork" else "waitingWifi") else "queued"
        }
        persist()
        return !user
    }

    @Synchronized fun detach(runner: OfflineModelTransfer) {
        if (transfer === runner) transfer = null
    }

    @Synchronized fun notifyAfterWorker(expected: OfflineModelTask) {
        if (task === expected && expected.state in setOf("downloaded", "failed")) {
            OfflineModelNotifications.show(context, expected, bytes(expected))
        }
    }

    fun retainedBytes(current: OfflineModelTask): Long = current.files.sumOf { file ->
        file.retainedBytes(archive(current, file).length(), partial(current, file).length())
    }

    fun bytes(current: OfflineModelTask): Long = current.files.sumOf { file ->
        val archive = archive(current, file)
        if (file.verified && archive.length() == file.spec.bytes) file.spec.bytes
        else partial(current, file).length().coerceIn(0, file.spec.bytes)
    }

    private fun persist() {
        val current = task ?: return
        current.updated = System.currentTimeMillis()
        val files = JSONArray()
        current.files.forEach { f ->
            files.put(JSONObject().put("id", f.spec.id).put("bytes", f.spec.bytes).put("sha256", f.spec.sha256)
                .put("primary", f.spec.primary).put("fallback", f.spec.fallback).put("source", f.source)
                .put("retry", f.retry).put("retryAt", f.retryAt).put("etag", f.etag).put("modified", f.modified)
                .put("verified", f.verified))
        }
        val json = JSONObject().put("token", current.token).put("version", current.version)
            .put("cellular", current.cellular).put("state", current.state).put("file", current.file)
            .put("error", current.error).put("files", files).put("updated", current.updated)
            .put("installation", current.installation).put("installationProgress", current.installationProgress)
        // Synchronous commits make cancellation durable before the platform job is removed.
        check(preferences.edit().putString("task", json.toString()).commit()) { "无法保存模型下载进度" }
    }

    private fun load(): OfflineModelTask? = runCatching {
        val json = JSONObject(preferences.getString("task", null) ?: return null)
        val array = json.getJSONArray("files")
        val records = (0 until array.length()).map { index ->
            val f = array.getJSONObject(index)
            OfflineModelRecord(OfflineModelFile(f.getString("id"), f.getLong("bytes"), f.getString("sha256"),
                f.getString("primary"), f.getString("fallback"))).apply {
                source = if (f.optString("source") == "fallback") "fallback" else source
                retry = f.optInt("retry").coerceIn(0, OfflineModelPolicy.retryLimit(source))
                retryAt = f.optLong("retryAt")
                etag = f.optString("etag")
                modified = f.optString("modified")
                verified = f.optBoolean("verified")
            }
        }
        val version = json.getString("version")
        OfflineModelPolicy.validate(version, records.map { it.spec })
        OfflineModelTask(json.getString("token"), version, json.optBoolean("cellular"), records).apply {
            state = json.getString("state")
            file = json.optString("file")
            error = json.optString("error").takeIf { it.isNotBlank() && it != "null" }
            updated = json.optLong("updated")
            installation = json.optString("installation")
            installationProgress = json.optDouble("installationProgress", 0.0)
        }
    }.getOrNull()
}
