package net.icxl.app.voiceminutes

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import androidx.work.Constraints
import androidx.work.Data
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequest
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

internal object OfflineModelNetworks {
    fun request(cellular: Boolean): NetworkRequest = NetworkRequest.Builder()
        .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        .apply { if (!cellular) addTransportType(NetworkCapabilities.TRANSPORT_WIFI) }
        .build()

    fun allowed(context: Context, network: Network, cellular: Boolean): Boolean {
        val capabilities = context.getSystemService(ConnectivityManager::class.java)
            .getNetworkCapabilities(network) ?: return false
        return capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) &&
            OfflineModelPolicy.wifiAllowed(
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI),
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR),
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN), cellular,
            )
    }

    @Suppress("DEPRECATION")
    fun choose(context: Context, cellular: Boolean): Network? {
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        return connectivity.allNetworks.firstOrNull { allowed(context, it, cellular) }
    }
}

internal object OfflineModelScheduling {
    const val JOB = 4217
    const val WORK = "vm_offline_models"
    const val TOKEN = "offline_model_token"

    fun schedule(context: Context, task: OfflineModelTask, visible: Boolean) {
        if (Build.VERSION.SDK_INT >= 34) {
            check(visible)
            val extras = PersistableBundle().apply { putString(TOKEN, task.token) }
            val job = JobInfo.Builder(JOB, ComponentName(context, OfflineModelJobService::class.java))
                .setUserInitiated(true)
                .setRequiredNetwork(OfflineModelNetworks.request(task.cellular))
                .setEstimatedNetworkBytes(task.files.sumOf { it.spec.bytes }, 0)
                .setPersisted(true)
                .setExtras(extras)
                .build()
            check(context.getSystemService(JobScheduler::class.java).schedule(job) == JobScheduler.RESULT_SUCCESS)
        } else {
            val constraints = Constraints.Builder().apply {
                if (Build.VERSION.SDK_INT >= 28) {
                    setRequiredNetworkRequest(OfflineModelNetworks.request(task.cellular), NetworkType.CONNECTED)
                } else {
                    // API 26–27 cannot express Wi-Fi to WorkManager. Be conservative
                    // in scheduling, then enforce the actual transport at every GET.
                    setRequiredNetworkType(if (task.cellular) NetworkType.CONNECTED else NetworkType.UNMETERED)
                }
            }.build()
            val request = OneTimeWorkRequest.Builder(OfflineModelWorker::class.java)
                .setInputData(Data.Builder().putString(TOKEN, task.token).build())
                .setConstraints(constraints)
                .setBackoffCriteria(androidx.work.BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(WORK, ExistingWorkPolicy.REPLACE, request)
        }
    }

    fun cancel(context: Context) {
        if (Build.VERSION.SDK_INT >= 34) context.getSystemService(JobScheduler::class.java).cancel(JOB)
        else WorkManager.getInstance(context).cancelUniqueWork(WORK)
    }
}

internal object OfflineModelNotifications {
    const val NOTE = 4218
    const val OPEN = "net.icxl.app.voiceminutes.OFFLINE_MODELS"
    private const val CHANNEL = "vm_offline_models"

    fun build(context: Context, task: OfflineModelTask, bytes: Long): Notification {
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "离线转写模型", NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(context, NOTE,
            Intent(context, MainActivity::class.java).setAction(OPEN)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val total = task.files.sumOf { it.spec.bytes }
        val text = when {
            task.installation == "extracting" -> "正在解压模型"
            task.installation == "checking" -> "正在检查模型"
            else -> when (task.state) {
                "waitingWifi" -> "等待 Wi-Fi，可在应用内允许移动网络"
                "waitingNetwork" -> "等待网络连接"
                "retrying" -> "连接失败，正在重试"
                "switching" -> "正在切换模型来源"
                "verifying" -> "正在校验下载文件"
                "downloaded" -> "文件已下载，返回应用继续准备"
                "failed" -> task.error ?: "下载失败，请返回应用重试"
                "queued" -> "等待系统开始下载"
                else -> java.lang.String.format(java.util.Locale.ROOT, "%.1f / %.1f MB", bytes / 1e6, total / 1e6)
            }
        }
        val ongoing = task.transferring()
        val builder = Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_notify)
            .setContentTitle("离线转写模型")
            .setContentText(text)
            .setContentIntent(open)
            .setOnlyAlertOnce(true)
            .setOngoing(ongoing)
            .setAutoCancel(!ongoing)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
        if (ongoing || task.installation.isNotEmpty()) {
            val progress = if (task.installation.isNotEmpty()) (task.installationProgress * 1000).toInt()
                else (bytes * 1000 / total.coerceAtLeast(1)).toInt()
            builder.setProgress(1000, progress, task.state in setOf("queued", "verifying", "switching"))
        }
        if (ongoing) {
            val cancel = PendingIntent.getBroadcast(context, NOTE,
                Intent(context, OfflineModelCancelReceiver::class.java)
                    .setData(Uri.parse("voiceminutes-offline://cancel/${task.token}"))
                    .putExtra(OfflineModelScheduling.TOKEN, task.token),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            builder.addAction(Notification.Action.Builder(null, "取消下载", cancel).build())
        }
        return builder.build()
    }

    fun show(context: Context, task: OfflineModelTask, bytes: Long) {
        // Notification permission denial must not fail an otherwise valid transfer.
        runCatching { context.getSystemService(NotificationManager::class.java).notify(NOTE, build(context, task, bytes)) }
    }

    fun clear(context: Context) { context.getSystemService(NotificationManager::class.java).cancel(NOTE) }
}

class OfflineModelCancelReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val token = intent.getStringExtra(OfflineModelScheduling.TOKEN) ?: return
        OfflineModels.get(context).cancel(token)
    }
}

class OfflineModelJobService : JobService() {
    private val active = ConcurrentHashMap<String, OfflineModelTransfer>()
    private val main = Handler(Looper.getMainLooper())
    private val executor = Executors.newCachedThreadPool()

    override fun onStartJob(params: JobParameters): Boolean {
        if (Build.VERSION.SDK_INT < 34) return false
        val token = params.extras.getString(OfflineModelScheduling.TOKEN) ?: return false
        val models = OfflineModels.get(this)
        val task = models.current(token) ?: return false
        try {
            setNotification(params, OfflineModelNotifications.NOTE,
                OfflineModelNotifications.build(this, task, models.bytes(task)), JOB_END_NOTIFICATION_POLICY_DETACH)
        } catch (_: Exception) {
            models.update(token) { it.state = "failed"; it.cellular = false; it.error = "系统无法显示下载任务，请返回应用重试" }
            return false
        }
        val runner = OfflineModelTransfer(models, token, AtomicReference(params.network))
        active[token] = runner
        executor.execute {
            runner.run()
            main.post {
                if (active.remove(token, runner)) jobFinished(params, false)
            }
        }
        return true
    }

    override fun onNetworkChanged(params: JobParameters) {
        val token = params.extras.getString(OfflineModelScheduling.TOKEN) ?: return
        active[token]?.updateNetwork(params.network)
    }

    override fun onStopJob(params: JobParameters): Boolean {
        val token = params.extras.getString(OfflineModelScheduling.TOKEN) ?: return false
        active.remove(token)?.stop()
        val user = Build.VERSION.SDK_INT >= 31 && params.stopReason == JobParameters.STOP_REASON_USER
        return OfflineModels.get(this).stopped(token, user)
    }

    override fun onDestroy() {
        active.values.forEach { it.stop() }
        active.clear()
        executor.shutdownNow()
        super.onDestroy()
    }
}

class OfflineModelWorker(context: Context, parameters: WorkerParameters) : Worker(context, parameters) {
    @Volatile private var runner: OfflineModelTransfer? = null

    override fun doWork(): Result {
        // API 34+ must always use UIDT, including after an app upgrade.
        if (Build.VERSION.SDK_INT >= 34) return Result.success()
        val token = inputData.getString(OfflineModelScheduling.TOKEN) ?: return Result.failure()
        val models = OfflineModels.get(applicationContext)
        val task = models.current(token) ?: return Result.success()
        return try {
            val notification = OfflineModelNotifications.build(applicationContext, task, models.bytes(task))
            val foreground = if (Build.VERSION.SDK_INT >= 29) ForegroundInfo(OfflineModelNotifications.NOTE,
                notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
                else ForegroundInfo(OfflineModelNotifications.NOTE, notification)
            setForegroundAsync(foreground).get()
            OfflineModelTransfer(models, token).also { runner = it }.run()
            // WorkManager removes its FGS notification on completion. Publish the
            // handoff notification again once its foreground service has stopped.
            Handler(Looper.getMainLooper()).postDelayed({
                models.notifyAfterWorker(task)
            }, 1000)
            Result.success()
        } catch (_: Exception) {
            if (!isStopped) models.update(token) {
                it.state = "failed"; it.cellular = false; it.error = "系统中断了下载，请返回应用重试"
            }
            Result.success()
        } finally {
            runner = null
        }
    }

    override fun onStopped() {
        runner?.stop()
        val token = inputData.getString(OfflineModelScheduling.TOKEN) ?: return
        OfflineModels.get(applicationContext).stopped(token, false)
    }
}
