package net.icxl.app.voiceminutes

import android.app.*
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import java.util.Locale
import java.util.concurrent.atomic.AtomicInteger

private const val CHANNEL = "vm_processing"
private const val NOTE = 220
private const val MAX_RUNTIME_MS = 6L * 60 * 60 * 1000

// A single user-initiated import or transcription. Lifecycle transitions run
// on the main thread. The decoder publishes counters directly from its worker.
internal class ProcessingJob(var importing: Boolean) {
    companion object {
        private val sequence = AtomicInteger()
        var current: ProcessingJob? = null
            private set

        fun importStatus(): Map<String, Any> {
            val job = current?.takeIf { it.importing }
            return mapOf(
                "stage" to (job?.stage ?: ""),
                "processedMs" to (job?.processedMs ?: 0L),
                "totalMs" to (job?.totalMs ?: 0L),
                "bytes" to (job?.bytes ?: 0L),
                "background" to (job?.background ?: false)
            )
        }
    }

    val id = sequence.incrementAndGet()
    @Volatile var stage = if (importing) "正在准备导入" else "准备处理"
    @Volatile var processedMs = 0L
    @Volatile var totalMs = 0L
    @Volatile var bytes = 0L
    @Volatile var cancelled = false
    @Volatile var expired = false
    var percent = 0
    var background = false
    private var callback: ((Boolean) -> Unit)? = null
    var service: ProcessingService? = null

    fun checkActive() {
        if (expired) throw AudioProblem("后台处理已超时，请返回前台重试")
        if (cancelled) throw AudioProblem("已取消导入")
    }

    var handover = false
    fun completeImport(automatic: Boolean) {
        if (!automatic || !background || expired || cancelled) {
            finish()
            return
        }
        // A second FGS may no longer be permitted once the screen is locked.
        // Keep the first promotion while Dart commits metadata and enters ASR.
        importing = false
        handover = true
        stage = "准备处理"
        Handler(Looper.getMainLooper()).postDelayed({
            if (handover) finish()
        }, 10000)
    }

    fun register() {
        check(current == null)
        current = this
    }

    fun launch(context: Context, ready: (Boolean) -> Unit) {
        if (current !== this || cancelled) {
            ready(false)
            return
        }
        callback = ready
        try {
            val intent = Intent(context, ProcessingService::class.java).putExtra("id", id)
            context.startForegroundService(intent)
            Handler(Looper.getMainLooper()).postDelayed({
                if (current === this && callback != null) promoted(false)
            }, 5000)
        } catch (_: Exception) {
            // Android can reject a start if the user has already switched apps.
            promoted(false)
        }
    }

    fun promoted(ok: Boolean) {
        background = ok
        val action = callback
        callback = null
        action?.invoke(ok)
    }

    fun finish() {
        if (current !== this) return
        current = null
        background = false
        callback = null
        service?.finish(this)
    }
}

class ProcessingService : Service() {
    private val main = Handler(Looper.getMainLooper())
    private val manager by lazy { getSystemService(NotificationManager::class.java)!! }
    private var lock: PowerManager.WakeLock? = null
    private var job: ProcessingJob? = null
    private val tick = object : Runnable {
        override fun run() {
            val active = job ?: return
            runCatching { manager.notify(NOTE, notification(active)) }
            main.postDelayed(this, 1000)
        }
    }

    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val task = ProcessingJob.current
        if (task == null || task.id != intent?.getIntExtra("id", 0)) {
            if (job == null) stopSelf(startId)
            return START_NOT_STICKY
        }
        job = task
        task.service = this
        try {
            manager.createNotificationChannel(NotificationChannel(CHANNEL, "音频导入与会议处理", NotificationManager.IMPORTANCE_LOW))
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(NOTE, notification(task), ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(NOTE, notification(task))
            }
            val wake = getSystemService(PowerManager::class.java)!!
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "VoiceMinutes:Processing")
            wake.acquire(MAX_RUNTIME_MS)
            lock = wake
            main.postDelayed(tick, 1000)
        } catch (_: Exception) {
            finish(task)
            task.promoted(false)
            return START_NOT_STICKY
        }
        task.promoted(true)
        return START_NOT_STICKY
    }

    private fun elapsed(ms: Long): String =
        String.format(Locale.ROOT, "%02d:%02d:%02d", ms / 3600000, ms / 60000 % 60, ms / 1000 % 60)

    private fun notification(task: ProcessingJob): Notification {
        val tap = PendingIntent.getActivity(this, 1, Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        // Never display file names, meeting titles, transcripts or participant names.
        val stage = when {
            task.importing -> if (task.cancelled) "正在取消导入" else task.stage
            "压缩" in task.stage -> "本机压缩录音"
            "上传" in task.stage -> "上传录音"
            "排队" in task.stage -> "百炼排队中"
            "下载" in task.stage -> "下载转写结果"
            "发言人" in task.stage -> "区分发言人"
            "转写" in task.stage -> "语音转写"
            "纠错" in task.stage || "校对" in task.stage -> "校对文字"
            "核查" in task.stage -> "核查纪要"
            task.percent >= 71 -> "生成纪要"
            else -> "处理会议"
        }
        val total = task.totalMs
        val ms = task.processedMs
        val pct = if (!task.importing) task.percent else if (total > 0L)
            (ms * 100L / total).coerceIn(0, 100).toInt() else 0
        val progress = if (!task.importing) "$pct%" else if (total > 0L)
            "${elapsed(ms)} / ${elapsed(total)}" else elapsed(ms)
        val note = Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_notify)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentTitle(if (task.importing) "声笺 · 导入录音" else "声笺 · 会议处理")
            .setContentText("$stage · $progress")
            .setProgress(100, pct, task.importing && total == 0L)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setOngoing(true)
            .setContentIntent(tap)
        if (Build.VERSION.SDK_INT >= 31) note.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        return note.build()
    }

    private fun detach() {
        main.removeCallbacks(tick)
        lock?.let { runCatching { if (it.isHeld) it.release() } }
        lock = null
        job?.service = null
        job?.background = false
        job = null
    }

    internal fun finish(task: ProcessingJob) {
        if (job !== task) return
        detach()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        job?.expired = true
        detach()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        detach()
        super.onDestroy()
    }
}
