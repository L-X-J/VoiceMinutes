package net.icxl.app.voiceminutes

import android.Manifest
import android.app.*
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.*
import android.os.*
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.sqrt

private const val NOTE = 219
private const val CHANNEL = "vm_recording"
private const val BEGIN = "vm.start"
private const val PAUSE = "vm.pause"
private const val RESUME = "vm.resume"
private const val STOP = "vm.stop"
internal const val OPEN_JOURNAL = "vm.openJournal"

internal object Mic {
    @Volatile var journal: JournalInput? = null
    @Volatile var state = "idle"
    @Volatile var level = 0.0
    @Volatile var error: String? = null
    @Volatile var ms = 0L
    @Volatile var dir = ""
    @Volatile var stopping = false
    @Volatile private var started = CountDownLatch(0)
    @Volatile var finished = CountDownLatch(0)
    private var initialized = false
    private fun prefs(context: Context) = context.getSharedPreferences("active_mic", Context.MODE_PRIVATE)

    @Synchronized
    fun initialize(context: Context) {
        if (initialized) return
        initialized = true
        dir = prefs(context).getString("current", "") ?: ""
        if (dir.isNotBlank()) {
            ms = runCatching { AudioVault.open(AudioVault.dir(context, dir)).duration() }.getOrDefault(0L)
            error = "录音意外中断，已恢复保存的片段"
        }
    }

    @Synchronized
    fun acknowledge(context: Context) {
        check(state == "idle" && finished.count == 0L)
        prefs(context).edit().remove("current").commit()
        journal = null
        dir = ""
        ms = 0L
        error = null
    }

    fun status(context: Context): Map<String, Any?> {
        initialize(context)
        // The in-memory queue is gone after process death. The marker still
        // identifies an interrupted journal session so the UI can report it.
        val daily = journal != null || dir.substringAfterLast('/').let { it.length == 32 && it.startsWith("journal_") }
        val current = state
        return mapOf("journal" to daily, "state" to if (current == "waiting") "paused" else current,
            "autoResume" to (current == "waiting"), "dir" to dir, "ms" to ms, "level" to level, "error" to error)
    }

    fun begin(context: Context, folder: File, encrypted: Boolean = true, daily: Boolean = false, location: Boolean = false) {
        synchronized(this) {
            initialize(context)
            if (state != "idle" || finished.count != 0L || dir.isNotBlank()) {
                throw AudioProblem("请先保存当前录音")
            }
            error = null
            ms = 0
            stopping = false
            journal = if (daily) JournalInput() else null
            dir = folder.path
            started = CountDownLatch(1)
            finished = CountDownLatch(1)
            state = "recording"
            try {
                if (!prefs(context).edit().putString("current", dir).commit()) throw AudioProblem("无法保存录音状态")
                context.startForegroundService(Intent(context, RecordingService::class.java).setAction(BEGIN)
                    .putExtra("encrypted", encrypted).putExtra("location", daily && location))
            } catch (e: Exception) {
                done("无法启动录音，请在应用前台重试")
                acknowledge(context)
                throw AudioProblem("无法启动录音，请在应用前台重试")
            }
        }
        if (!started.await(15, TimeUnit.SECONDS)) {
            stopping = true
            throw AudioProblem("启动录音超时")
        }
        if (state == "idle" && ms == 0L) {
            val problem = error ?: "录音失败"
            acknowledge(context)
            throw AudioProblem(problem)
        }
    }

    fun ready() = started.countDown()

    @Synchronized
    fun done(problem: String?) {
        if (problem != null) error = problem
        level = 0.0
        state = "idle"
        finished.countDown()
        ready()
    }

    @Synchronized
    fun pause(reason: String? = null) {
        if ((state == "recording" || state == "waiting") && started.count == 0L) {
            state = "paused"
            level = 0.0
            error = reason
        }
    }

    @Synchronized
    fun resume() {
        if (state == "paused") {
            error = null
            state = "recording"
        }
    }

    // Never let a delayed system callback undo a pause from the UI or notification.
    @Synchronized
    fun updateSilenced(silenced: Boolean): Boolean {
        if (journal == null || stopping) return false
        if (silenced && state == "recording") {
            state = "waiting"
            level = 0.0
        } else if (!silenced && state == "waiting") {
            state = "recording"
        } else return false
        return true
    }
}

class RecordingService : Service() {
    private var worker: Thread? = null
    private val main = Handler(Looper.getMainLooper())
    private val manager by lazy { getSystemService(NotificationManager::class.java)!! }

    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (Mic.state == "idle") {
            stopSelf()
            return START_NOT_STICKY
        }
        when (intent?.action) {
            BEGIN -> if (worker == null) {
                try {
                    manager.createNotificationChannel(NotificationChannel(CHANNEL, "正在录音", NotificationManager.IMPORTANCE_LOW))
                    val provider = if (intent.getBooleanExtra("location", false) &&
                        checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
                    ) JournalInput.availableProvider(this) else null
                    if (Build.VERSION.SDK_INT >= 30) {
                        val type = ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
                        try {
                            startForeground(NOTE, notification(), if (provider != null) type or ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION else type)
                            if (provider != null) Mic.journal?.enableLocation(this, provider)
                        } catch (_: SecurityException) {
                            startForeground(NOTE, notification(), type)
                        }
                    } else {
                        if (Build.VERSION.SDK_INT == 29) {
                            startForeground(NOTE, notification(), if (provider != null) ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION else 0)
                        } else {
                            startForeground(NOTE, notification())
                        }
                        if (provider != null) Mic.journal?.enableLocation(this, provider)
                    }
                    val encrypted = intent.getBooleanExtra("encrypted", true)
                    worker = Thread({ capture(encrypted) }, "VM.microphone").also { it.start() }
                } catch (e: Exception) {
                    Mic.journal?.stopLocation()
                    Mic.done("无法开启后台录音，请检查麦克风权限")
                    stopSelf()
                }
            }
            PAUSE -> Mic.pause()
            RESUME -> Mic.resume()
            STOP -> Mic.stopping = true
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        if (worker != null) Mic.stopping = true
        super.onDestroy()
    }

    private fun notification(): Notification {
        val state = Mic.state
        val waiting = state == "waiting"
        val paused = state == "paused" || waiting
        val daily = Mic.journal != null
        val flag = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        val open = Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        if (daily) open.action = OPEN_JOURNAL
        val activity = PendingIntent.getActivity(this, 0, open, flag)
        val title = when {
            waiting -> "长录音等待自动恢复"
            daily && paused -> "长录音已暂停"
            daily -> "长录音中"
            paused -> "录音已暂停"
            else -> "正在录音"
        }
        fun action(title: String, key: String): Notification.Action {
            val pi = PendingIntent.getService(this, 0, Intent(this, RecordingService::class.java).setAction(key), flag)
            return Notification.Action.Builder(null, title, pi).build()
        }
        val n = Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_notify)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentIntent(activity)
            .setContentTitle("声笺 · $title")
            .setContentText(Mic.error ?: if (daily) "轻触返回每日记录" else "轻触返回录音")
            .setWhen(System.currentTimeMillis() - Mic.ms)
            .setShowWhen(!paused)
            .setUsesChronometer(!paused)
            .addAction(when {
                waiting -> action("保持暂停", PAUSE)
                paused -> action("继续", RESUME)
                else -> action("暂停", PAUSE)
            })
            .addAction(action("结束录音", STOP))
        if (daily && paused) n.setSubText(android.text.format.DateUtils.formatElapsedTime(Mic.ms / 1000))
        if (Build.VERSION.SDK_INT >= 31) n.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        return n.build()
    }

    @android.annotation.SuppressLint("MissingPermission")
    private fun microphone(): AudioRecord {
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            throw AudioProblem("请先允许麦克风权限")
        }
        for (rate in listOf(RATE, 48000, 44100)) {
            val channel = AudioFormat.CHANNEL_IN_MONO
            val encoding = AudioFormat.ENCODING_PCM_16BIT
            val min = AudioRecord.getMinBufferSize(rate, channel, encoding)
            if (min <= 0) continue
            val mic = runCatching {
                AudioRecord(MediaRecorder.AudioSource.MIC, rate, channel, encoding, maxOf(rate * 2, min * 2))
            }.getOrNull() ?: continue
            if (mic.state == AudioRecord.STATE_INITIALIZED) return mic
            mic.release()
        }
        throw AudioProblem("无法打开麦克风，请关闭其他录音应用")
    }

    @android.annotation.SuppressLint("WakelockTimeout")
    private fun capture(encrypted: Boolean) {
        var mic: AudioRecord? = null
        var vault: AudioVault? = null
        var wake: PowerManager.WakeLock? = null
        var issue: String? = null
        try {
            val journal = Mic.journal
            val sink = if (journal != null) MonoSink(journal::append) else {
                val file = AudioVault.create(AudioVault.dir(this, Mic.dir), encrypted = encrypted)
                vault = file
                MonoSink(file)
            }
            var frames = 0L
            val recorder = microphone()
            mic = recorder
            val rate = recorder.sampleRate
            val samples = ShortArray(rate / 25)
            val lock = getSystemService(PowerManager::class.java)!!.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "VoiceMinutes:Recording")
            wake = lock
            lock.setReferenceCounted(false)
            lock.acquire()
            var running = false
            var lastCheck = 0L
            while (!Mic.stopping) {
                if (Mic.state == "paused") {
                    if (running) {
                        recorder.stop()
                        journal?.pause()
                        journal?.stopLocation()
                        running = false
                        manager.notify(NOTE, notification())
                        lock.release()
                    }
                    Thread.sleep(80)
                    continue
                }
                if (!running) {
                    if (!lock.isHeld) lock.acquire()
                    recorder.startRecording()
                    if (recorder.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                        throw AudioProblem("无法开始录音，麦克风可能被占用")
                    }
                    running = true
                    lastCheck = 0L
                    journal?.locate(this)
                    manager.notify(NOTE, notification())
                    Mic.ready()
                }
                val count = recorder.read(samples, 0, samples.size)
                if (count <= 0) throw AudioProblem("麦克风已断开，请检查音频设备")
                val now = SystemClock.elapsedRealtime()
                if (Build.VERSION.SDK_INT >= 29 && now - lastCheck > 500) {
                    lastCheck = now
                    val silenced = recorder.activeRecordingConfiguration?.isClientSilenced
                    if (journal != null) {
                        // Stay subscribed while Android supplies silence. Restarting
                        // AudioRecord would compete with the foreground microphone.
                        if (silenced != null && Mic.updateSilenced(silenced)) {
                            if (silenced) {
                                journal.pause()
                                journal.stopLocation()
                            } else if (Mic.state == "recording" && !Mic.stopping) {
                                journal.locate(this)
                            }
                            manager.notify(NOTE, notification())
                        }
                    } else if (silenced == true) {
                        Mic.pause("麦克风被占用或静音，已暂停录音")
                        continue
                    }
                }
                if (journal != null && (Mic.state != "recording" || Mic.stopping)) continue
                var peak = 0
                for (i in 0 until count) {
                    val value = samples[i].toInt()
                    peak = maxOf(peak, abs(value))
                    sink.sample(value, rate)
                }
                sink.drain()
                frames += count
                Mic.ms = vault?.ms ?: (frames * 1000 / rate)
                Mic.level = sqrt(peak / 32768.0)
            }
        } catch (e: Exception) {
            issue = if (e is AudioProblem) e.message else "录音中断，请检查麦克风与可用存储空间"
        } finally {
            Mic.journal?.stopLocation()
            runCatching { mic?.release() }
            if (vault != null) {
                try {
                    vault.flush()
                } catch (_: Exception) {
                    issue = "最后一段未能写入，请检查剩余空间"
                }
                Mic.ms = runCatching { vault.duration() }.getOrDefault(0L)
            }
            if (wake?.isHeld == true) runCatching { wake.release() }
            main.post {
                worker = null
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                Mic.done(issue)
            }
        }
    }
}
