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

class MainActivity : FlutterActivity() {
    private val player by lazy { AudioPlayer(applicationContext) }
    private var shared: Uri? = null
    private var permission: Pair<MethodCall, MethodChannel.Result>? = null
    private var document: Pair<MethodCall, MethodChannel.Result>? = null

    companion object {
        // A long decode or backup must not delay notification controls.
        private val controls = Executors.newSingleThreadExecutor()
        private val io = Executors.newSingleThreadExecutor()
        private val reader = Executors.newSingleThreadExecutor()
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
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "vm/audio")
            .setMethodCallHandler { call, result ->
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
            "hasShare" -> result.success(shared != null)
            "discardShare" -> { shared = null; result.success(null) }
            "importShare" -> {
                val uri = shared
                shared = null
                if (uri == null) result.success(null) else execute(result, io) {
                    AudioImport.decode(applicationContext, uri, dir())
                }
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
                if (list.isEmpty()) {
                    startMic(call, result)
                } else {
                    permission = call to result
                    requestPermissions(list.toTypedArray(), REQUEST_MIC)
                }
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
                player.play(dir(), number("ms").toLong(), call.argument<Number>("speed")?.toFloat() ?: 1f)
                null
            }
            "pausePlayer" -> execute(result) { player.stop(false); null }
            "stopPlayer" -> execute(result) { player.stop(); null }
            "position" -> execute(result) { player.position() }
            else -> result.notImplemented()
        }
    }

    private fun startMic(call: MethodCall, result: MethodChannel.Result) {
        execute(result) {
            player.stop()
            Mic.begin(applicationContext, AudioVault.dir(applicationContext, call.argument("dir")))
            null
        }
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, grants: IntArray) {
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
        execute(result, io) {
            when (call.method) {
                "pick" -> AudioImport.decode(applicationContext, uri, AudioVault.dir(applicationContext, call.argument("dir")))
                "backup" -> Backups.save(applicationContext, uri, call)
                else -> Backups.restore(applicationContext, uri, call)
            }
        }
    }

    override fun onDestroy() {
        player.stop()
        super.onDestroy()
    }
}
