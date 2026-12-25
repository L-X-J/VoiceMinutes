package net.icxl.app.voiceminutes

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

private const val REQUEST_MIC = 8031
private const val REQUEST_DOCUMENT = 8032
private const val REQUEST_JOB = 8033
private const val REQUEST_MODEL_NOTIFICATIONS = 8034

class MainActivity : FlutterActivity() {
    private val player by lazy { AudioPlayer(applicationContext) }
    private val aac = AacEncoder()
    private var shared: Uri? = null
    private var audioChannel: MethodChannel? = null
    private var permissionReady: (() -> Unit)? = null
    private var resumeReady: (() -> Unit)? = null
    @Volatile private var visible = false
    private var permission: Pair<MethodCall, MethodChannel.Result>? = null
    private var document: Pair<MethodCall, MethodChannel.Result>? = null

    companion object {
        // A long decode or backup must not delay notification controls.
        private val controls = Executors.newSingleThreadExecutor()
        private val io = Executors.newSingleThreadExecutor()
        private val reader = Executors.newSingleThreadExecutor()
        private val encoding = Executors.newSingleThreadExecutor()
        private val offlineModels = Executors.newSingleThreadExecutor()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        incoming(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        incoming(intent)
    }

    @Suppress("DEPRECATION")
    private fun incoming(intent: Intent?) {
        if (intent?.action == OPEN_JOURNAL && Mic.journal != null) {
            audioChannel?.invokeMethod("openJournal", null)
            return
        }
        if (intent?.action == OfflineModelNotifications.OPEN) {
            OfflineModels.get(applicationContext).markOpen()
            return
        }
        if (intent?.action != Intent.ACTION_SEND || intent.type?.startsWith("audio/") != true) return
        val uri = runCatching { intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM) }.getOrNull()
        if (uri != null && externalContent(uri)) shared = uri
    }

    private fun externalContent(uri: Uri): Boolean {
        if (uri.scheme != "content") return false
        val authority = uri.authority ?: return false
        return !authority.substringAfter('@').startsWith(packageName)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "vm/offline_models")
            .setMethodCallHandler { call, result ->
                offlineModels.execute {
                    try {
                        val models = OfflineModels.get(applicationContext)
                        val value = when (call.method) {
                            "snapshot" -> models.snapshot()
                            "start" -> models.start(call.arguments as? Map<*, *> ?: emptyMap<Any, Any>(), visible)
                            "allowCellular" -> models.allowCellular(visible)
                            "cancel" -> models.cancel()
                            "installation" -> {
                                models.installation(call.arguments as? Map<*, *> ?: emptyMap<Any, Any>())
                                null
                            }
                            else -> {
                                runOnUiThread { result.notImplemented() }
                                return@execute
                            }
                        }
                        runOnUiThread {
                            result.success(value)
                            if (call.method == "start") requestModelNotifications()
                        }
                    } catch (error: Exception) {
                        val message = if (error is IllegalArgumentException || error is IllegalStateException)
                            error.message else "模型下载操作失败，请稍后重试"
                        runOnUiThread { result.error("vm_offline_models", message, null) }
                    }
                }
            }
        audioChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "vm/audio")
        audioChannel?.setMethodCallHandler { call, result ->
            try {
                dispatch(call, result)
            } catch (_: Exception) {
                result.error("vm_audio", "无法启动系统操作，请稍后重试", null)
            }
        }
    }

    private fun execute(
        result: MethodChannel.Result,
        queue: java.util.concurrent.Executor = controls,
        task: () -> Any?
    ) {
        queue.execute {
            try {
                val value = task()
                runOnUiThread { result.success(value) }
            } catch (e: Exception) {
                val message = if (e is AudioProblem) e.message else "操作失败，请检查录音是否完整及可用存储空间"
                runOnUiThread { result.error("vm_audio", message, null) }
            }
        }
    }

    private fun dispatch(call: MethodCall, result: MethodChannel.Result) {
        fun dir() = AudioVault.dir(applicationContext, call.argument<String>("dir"))
        fun number(name: String) = call.argument<Number>(name) ?: 0
        when (call.method) {
            "appVersion" -> {
                @Suppress("DEPRECATION")
                val app = packageManager.getPackageInfo(packageName, 0)
                @Suppress("DEPRECATION")
                val build = if (Build.VERSION.SDK_INT >= 28) app.longVersionCode else app.versionCode.toLong()
                result.success(mapOf("version" to app.versionName, "build" to build,
                    "arm64" to Build.SUPPORTED_ABIS.contains("arm64-v8a")))
            }
            "importStatus" -> result.success(ProcessingJob.importStatus())
            "cancelImport" -> {
                ProcessingJob.current?.takeIf { it.importing }?.let {
                    it.cancelled = true
                    it.stage = "正在取消导入"
                }
                result.success(null)
            }
            "processingStart" -> {
                val active = ProcessingJob.current
                if (active != null && active.handover && active.background) {
                    active.handover = false
                    result.success(true)
                } else {
                    if (active?.handover == true) active.finish()
                    if (ProcessingJob.current != null) result.success(false)
                    else beginJob(false) { _, ok -> result.success(ok) }
                }
            }
            "processingActive" -> result.success(ProcessingJob.current?.background == true)
            "processingUpdate" -> {
                ProcessingJob.current?.takeUnless { it.importing }?.let {
                    it.stage = call.argument<String>("stage") ?: "处理会议"
                    it.percent = number("percent").toInt().coerceIn(0, 100)
                }
                result.success(null)
            }
            "encodeVaultAac" -> execute(result, encoding) {
                aac.encodeVault(
                    dir(),
                    number("start").toLong(), number("end").toLong(),
                    call.argument<Boolean>("first") == true, call.argument<Boolean>("last") == true,
                )
            }
            "encodeAac" -> execute(result, encoding) {
                val pcm = call.argument<ByteArray>("pcm") ?: throw AudioProblem("缺少音频片段")
                aac.encode(pcm, call.argument<Boolean>("first") == true, call.argument<Boolean>("last") == true)
            }
            "closeAac" -> execute(result, encoding) {
                aac.close()
                null
            }
            "processingEnd" -> {
                encoding.execute { aac.close() }
                ProcessingJob.current?.takeUnless { it.importing }?.finish()
                result.success(null)
            }
            "hasShare" -> result.success(shared != null)
            "discardShare" -> { shared = null; result.success(null) }
            "importShare" -> {
                val uri = shared
                shared = null
                if (uri == null) result.success(null) else importAudio(uri, call, result)
            }
            "pick", "backup", "restore" -> chooseFile(call, result)
            "start" -> {
                if (permission != null) {
                    result.error("busy", "正在请求录音授权", null)
                    return
                }
                val list = mutableListOf<String>()
                if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                    list.add(Manifest.permission.RECORD_AUDIO)
                }
                if (Build.VERSION.SDK_INT >= 33 &&
                    checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED &&
                    !getSharedPreferences("active_mic", MODE_PRIVATE).getBoolean("notified", false)) {
                    list.add(Manifest.permission.POST_NOTIFICATIONS)
                    getSharedPreferences("active_mic", MODE_PRIVATE).edit().putBoolean("notified", true).apply()
                }
                if (call.argument<Boolean>("location") == true &&
                    checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
                    list.add(Manifest.permission.ACCESS_COARSE_LOCATION)
                }
                if (list.isEmpty()) {
                    startMic(call, result)
                } else {
                    permission = call to result
                    requestPermissions(list.toTypedArray(), REQUEST_MIC)
                }
            }
            "journalDrain" -> execute(result) {
                val input = Mic.journal ?: throw AudioProblem("长录音已中断")
                val status = Mic.status(applicationContext)
                status + ("chunks" to input.drain())
            }
            "journalSave" -> execute(result, io) {
                val bytes = call.argument<ByteArray>("pcm") ?: throw AudioProblem("缺少语音片段")
                val vault = AudioVault.create(dir(), encrypted = true, importing = true)
                vault.append(bytes, bytes.size)
                vault.flush()
                null
            }
            "status" -> execute(result) { Mic.status(applicationContext) }
            "ack" -> execute(result) { Mic.acknowledge(applicationContext); null }
            "pause" -> execute(result) { Mic.pause(); null }
            "resume" -> execute(result) { Mic.resume(); null }
            "stop" -> execute(result) {
                Mic.stopping = true
                if (!Mic.finished.await(10, TimeUnit.SECONDS)) throw AudioProblem("正在保存录音，请稍后查看")
                Mic.status(applicationContext)
            }
            "read" -> execute(result, reader) {
                AudioVault.open(dir()).read(number("start").toLong(), number("end").toLong())
            }
            "recover" -> execute(result, reader) { AudioVault.open(dir()).duration() }
            "play" -> execute(result) {
                player.play(
                    dir(), number("ms").toLong(), call.argument<Number>("speed")?.toFloat() ?: 1f,
                    call.argument<Number>("endMs")?.toLong()
                )
                null
            }
            "pausePlayer" -> execute(result) { player.stop(false); null }
            "stopPlayer" -> execute(result) { player.stop(); null }
            "position" -> execute(result) { player.position() }
            else -> result.notImplemented()
        }
    }

    override fun onPostResume() {
        super.onPostResume()
        visible = true
        val resume = resumeReady
        resumeReady = null
        resume?.invoke()
    }

    override fun onPause() {
        visible = false
        super.onPause()
    }

    // The transfer has already been scheduled. Notification denial must not
    // interfere with it or reuse the recording/processing permission callback.
    private fun requestModelNotifications() {
        if (Build.VERSION.SDK_INT < 33 || !visible || permission != null || permissionReady != null ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return
        val prefs = getSharedPreferences("active_mic", MODE_PRIVATE)
        if (prefs.getBoolean("notified", false)) return
        prefs.edit().putBoolean("notified", true).apply()
        runCatching {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_MODEL_NOTIFICATIONS)
        }
    }

    private fun beginJob(importing: Boolean, ready: (ProcessingJob, Boolean) -> Unit) {
        val task = ProcessingJob(importing)
        task.register()
        val launch = { task.launch(applicationContext) { ok -> ready(task, ok) } }
        val prepare = {
            val prefs = getSharedPreferences("active_mic", MODE_PRIVATE)
            if (!task.cancelled && visible && Build.VERSION.SDK_INT >= 33 &&
                checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED &&
                !prefs.getBoolean("notified", false) && permission == null) {
                prefs.edit().putBoolean("notified", true).apply()
                permissionReady = launch
                try {
                    requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_JOB)
                } catch (_: Exception) {
                    permissionReady = null
                    launch()
                }
            } else {
                launch()
            }
        }
        // ACTION_OPEN_DOCUMENT delivers the URI just before onPostResume.
        if (importing && !visible) resumeReady = prepare else prepare()
    }

    private fun importAudio(uri: Uri, call: MethodCall, result: MethodChannel.Result) {
        ProcessingJob.current?.takeIf { it.handover }?.finish()
        if (ProcessingJob.current != null) {
            result.error("busy", "已有处理任务，请稍后重试", null)
            return
        }
        val auto = call.argument<Boolean>("autoProcess") == true
        beginJob(true) { job, _ ->
            execute(result, io) {
                var completed = false
                try {
                    val dir = AudioVault.dir(applicationContext, call.argument("dir"))
                    val data = AudioImport.decode(applicationContext, uri, dir, job, call.argument<Boolean>("encrypted") != false)
                    completed = true
                    data
                } catch (e: Exception) {
                    if (job.cancelled) null else throw e
                } finally {
                    runOnUiThread { job.completeImport(completed && auto) }
                }
            }
        }
    }

    private fun startMic(call: MethodCall, result: MethodChannel.Result) {
        execute(result) {
            player.stop()
            Mic.begin(applicationContext, AudioVault.dir(applicationContext, call.argument("dir")),
                call.argument<Boolean>("encrypted") != false,
                call.argument<Boolean>("journal") == true, call.argument<Boolean>("location") == true)
            null
        }
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, grants: IntArray) {
        if (code == REQUEST_MODEL_NOTIFICATIONS) return
        if (code == REQUEST_JOB) {
            val launch = permissionReady
            permissionReady = null
            if (visible) launch?.invoke() else resumeReady = launch
            return
        }
        if (code != REQUEST_MIC) {
            super.onRequestPermissionsResult(code, permissions, grants)
            return
        }
        val (call, result) = permission ?: return
        permission = null
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
            startMic(call, result)
        } else {
            result.error("permission", "需要麦克风权限。请在系统设置的「应用 · 声笺 · 权限」中允许录音。", null)
        }
    }

    @Suppress("DEPRECATION")
    private fun chooseFile(call: MethodCall, result: MethodChannel.Result) {
        if (document != null) {
            result.error("busy", "正在选择文件", null)
            return
        }
        val backup = call.method == "backup"
        val request = Intent(if (backup) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT)
        request.addCategory(Intent.CATEGORY_OPENABLE)
        request.type = when (call.method) {
            "pick" -> "audio/*"
            "backup" -> "application/octet-stream"
            else -> "*/*"
        }
        if (backup) request.putExtra(Intent.EXTRA_TITLE, "VoiceMinutes-${System.currentTimeMillis()}.vmb")
        startActivityForResult(request, REQUEST_DOCUMENT)
        document = call to result
    }

    @Deprecated("Activity result bridge for Flutter")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != REQUEST_DOCUMENT) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val (call, result) = document ?: return
        document = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) {
            result.success(if (call.method == "backup") false else null)
            return
        }
        if (!externalContent(uri)) {
            result.error("uri", "请选择系统文件管理器中的文件", null)
            return
        }
        if (call.method == "pick") {
            importAudio(uri, call, result)
            return
        }
        execute(result, io) {
            when (call.method) {
                "backup" -> Backups.save(applicationContext, uri, call)
                else -> Backups.restore(applicationContext, uri, call)
            }
        }
    }

    override fun onDestroy() {
        // Home/lock only pause the Activity. If the Flutter engine is actually
        // destroyed, do not leave its wake lock or unfinished import behind.
        ProcessingJob.current?.let {
            if (it.importing) it.cancelled = true
            it.finish()
        }
        permissionReady = null
        resumeReady = null
        encoding.execute { aac.close() }
        player.stop()
        super.onDestroy()
    }
}
