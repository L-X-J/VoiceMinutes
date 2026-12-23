package net.icxl.app.voiceminutes

import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import java.util.concurrent.locks.ReentrantLock

private class OfflineTransferStopped : IOException()
private class OfflineTransferNetwork : IOException()
private class OfflineTransferBadPackage : IOException()
private class OfflineTransferMissing : IOException()
private class OfflineTransferStorage : IOException()

/** A single file writer, independent of a Flutter engine or Activity lifetime. */
internal class OfflineModelTransfer(
    private val models: OfflineModels,
    val token: String,
    // Only WorkManager may choose its own network. A UIDT job with a null
    // assignment must wait for the scheduler to provide a replacement.
    private val scheduledNetwork: AtomicReference<Network?>? = null,
) {
    companion object {
        // Cancellation does not instantly stop an I/O syscall. The replacement
        // generation waits here until the old writer has closed every handle.
        private val writer = ReentrantLock()
        private const val RESERVE = 64L * 1024 * 1024
    }

    @Volatile private var stopped = false
    @Volatile private var connection: HttpURLConnection? = null
    @Volatile private var connectedNetwork: Network? = null
    private val blocked = ConcurrentHashMap.newKeySet<Network>()
    private val networkInterrupted = AtomicBoolean()
    private val context = models.context
    private val connectivity = context.getSystemService(ConnectivityManager::class.java)
    private var lastProgress = 0L

    fun stop() { stopped = true; connection?.disconnect() }
    fun updateNetwork(network: Network?) {
        val assignment = scheduledNetwork ?: return
        if (assignment.getAndSet(network) != network) interruptNetwork()
    }

    private fun interruptNetwork() { networkInterrupted.set(true); connection?.disconnect() }

    private fun checkActive() {
        if (stopped || models.current(token) == null || Thread.currentThread().isInterrupted) throw OfflineTransferStopped()
    }

    private fun permitted(network: Network, task: OfflineModelTask): Boolean =
        (scheduledNetwork == null || scheduledNetwork.get() == network) &&
            !blocked.contains(network) && OfflineModelNetworks.allowed(context, network, task.cellular)

    private fun network(task: OfflineModelTask): Network? {
        val candidate = if (scheduledNetwork != null) scheduledNetwork.get()
            else OfflineModelNetworks.choose(context, task.cellular)
        return candidate?.takeIf { permitted(it, task) }
    }

    private fun pause(milliseconds: Long) {
        val end = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(milliseconds.coerceAtLeast(0))
        while (System.nanoTime() < end) {
            checkActive()
            Thread.sleep(minOf(250L, TimeUnit.NANOSECONDS.toMillis(end - System.nanoTime()).coerceAtLeast(1)))
        }
    }

    fun run() {
        var locked = false
        var registered = false
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onLost(network: Network) {
                if (connectedNetwork == network) interruptNetwork()
                blocked.remove(network)
            }
            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
                val task = models.current(token) ?: return
                if (connectedNetwork == network && !permitted(network, task)) interruptNetwork()
            }
            override fun onBlockedStatusChanged(network: Network, isBlocked: Boolean) {
                if (isBlocked) blocked.add(network) else blocked.remove(network)
                if (isBlocked && connectedNetwork == network) interruptNetwork()
            }
        }
        try {
            while (!locked) {
                checkActive()
                locked = writer.tryLock(250, TimeUnit.MILLISECONDS)
            }
            val task = models.attach(token, this) ?: return
            connectivity.registerNetworkCallback(NetworkRequest.Builder()
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build(), callback)
            registered = true
            val directory = models.directory(task.version)
            if (!directory.isDirectory && !directory.mkdirs()) throw OfflineTransferStorage()
            val remaining = task.files.sumOf { it.spec.bytes } - models.retainedBytes(task)
            if (directory.usableSpace < remaining + RESERVE) throw OfflineTransferStorage()
            for (file in task.files) {
                checkActive()
                models.update(token) { it.file = file.spec.id; it.state = "verifying"; it.error = null }
                val archive = models.archive(task, file)
                if (valid(archive, file.spec)) {
                    models.update(token) { file.verified = true }
                    continue
                }
                if (archive.exists() && !archive.delete()) throw OfflineTransferStorage()
                models.update(token) { file.verified = false }
                download(task, file)
            }
            checkActive()
            models.update(token) {
                it.state = "downloaded"
                it.cellular = false
                it.error = null
            }
        } catch (_: OfflineTransferStopped) {
            // The stop callback or the newer generation owns subsequent state.
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        } catch (_: OfflineTransferStorage) {
            models.update(token) { it.state = "failed"; it.cellular = false; it.error = "存储空间不足，请释放空间后重试" }
        } catch (_: OfflineTransferBadPackage) {
            models.update(token) { it.state = "failed"; it.cellular = false; it.error = "模型文件校验失败，请重新下载" }
        } catch (_: OfflineTransferMissing) {
            models.update(token) { it.state = "failed"; it.cellular = false; it.error = "模型来源不可用，请稍后重试" }
        } catch (_: Exception) {
            models.update(token) { it.state = "failed"; it.cellular = false; it.error = "模型下载失败，请检查网络后重试" }
        } finally {
            connection?.disconnect()
            connection = null
            connectedNetwork = null
            if (registered) runCatching { connectivity.unregisterNetworkCallback(callback) }
            models.detach(this)
            if (locked) writer.unlock()
        }
    }

    private fun download(task: OfflineModelTask, file: OfflineModelRecord) {
        val partial = models.partial(task, file)
        while (true) {
            checkActive()
            if (partial.length() == file.spec.bytes) {
                models.update(token) { it.state = "verifying" }
                if (valid(partial, file.spec)) {
                    publish(task, file, partial)
                    return
                }
                reset(file, partial)
                if (!fallback(task, file, partial)) throw OfflineTransferBadPackage()
            }
            if (partial.length() > file.spec.bytes) reset(file, partial)
            val selected = network(task)
            if (selected == null) {
                models.update(token) { it.state = if (it.cellular) "waitingNetwork" else "waitingWifi" }
                pause(1000)
                continue
            }
            if (file.retryAt > System.currentTimeMillis()) {
                models.update(token) { it.state = "retrying" }
                pause((file.retryAt - System.currentTimeMillis()).coerceAtMost(5000))
                continue
            }
            models.update(token) { it.state = "downloading"; file.retryAt = 0 }
            try {
                networkInterrupted.set(false)
                request(task, file, partial, selected)
                if (partial.length() != file.spec.bytes) throw IOException("truncated")
                models.update(token) { it.state = "verifying" }
                if (!valid(partial, file.spec)) throw OfflineTransferBadPackage()
                publish(task, file, partial)
                return
            } catch (e: Exception) {
                checkActive()
                if (e is OfflineTransferStorage) throw e
                if (partial.parentFile!!.usableSpace < RESERVE) throw OfflineTransferStorage()
                // A disappearing or no-longer-permitted network never spends a retry
                // or switches source. The next request must acquire a fresh lease.
                if (e is OfflineTransferNetwork || networkInterrupted.getAndSet(false) || !permitted(selected, task)) continue
                if (e is OfflineTransferBadPackage || e is OfflineTransferMissing) {
                    reset(file, partial)
                    if (fallback(task, file, partial)) continue
                    throw e
                }
                if (file.retry < OfflineModelPolicy.retryLimit(file.source)) {
                    models.update(token) {
                        file.retry += 1
                        file.retryAt = System.currentTimeMillis() + (2000L shl (file.retry - 1))
                        it.state = "retrying"
                    }
                } else if (!fallback(task, file, partial)) {
                    throw e
                }
            } finally {
                connection?.disconnect()
                connection = null
                connectedNetwork = null
            }
        }
    }

    private fun fallback(task: OfflineModelTask, file: OfflineModelRecord, partial: File): Boolean {
        if (file.source != "primary") return false
        // Validators belong to one origin. Never append primary bytes to fallback.
        reset(file, partial)
        models.update(token) {
            file.source = "fallback"
            file.retry = 0
            file.retryAt = 0
            it.state = "switching"
        }
        pause(500)
        return true
    }

    private fun reset(file: OfflineModelRecord, partial: File) {
        checkActive()
        if (partial.exists() && !partial.delete()) throw OfflineTransferStorage()
        models.update(token) { file.etag = ""; file.modified = "" }
    }

    private fun valid(file: File, spec: OfflineModelFile): Boolean =
        OfflineModelPackages.valid(file, spec, ::checkActive)

    private fun publish(task: OfflineModelTask, file: OfflineModelRecord, partial: File) {
        checkActive()
        // SHA-256 was verified while holding the one-writer lock. Rename on the
        // same filesystem only after the package is complete and durable.
        if (!partial.renameTo(models.archive(task, file))) throw OfflineTransferStorage()
        models.update(token) { file.verified = true; file.retryAt = 0 }
    }

    private fun request(task: OfflineModelTask, file: OfflineModelRecord, partial: File, network: Network) {
        var offset = partial.length()
        val validator = file.validator
        if (offset > 0 && validator == null) {
            reset(file, partial)
            offset = 0
        }
        var url = URL(if (file.source == "primary") file.spec.primary else file.spec.fallback)
        var response: HttpURLConnection? = null
        for (redirect in 0..6) {
            checkActive()
            if (!permitted(network, task)) throw OfflineTransferNetwork()
            if (!OfflineModelPolicy.https(url.toExternalForm())) throw OfflineTransferBadPackage()
            // Never bindProcessToNetwork: recording/cloud requests retain their
            // original routing. Every redirect uses this same permitted Network.
            val current = network.openConnection(url) as? HttpURLConnection ?: throw IOException("protocol")
            response = current
            connectedNetwork = network
            connection = current
            current.instanceFollowRedirects = false
            current.connectTimeout = 20_000
            current.readTimeout = 20_000
            current.setRequestProperty("Accept-Encoding", "identity")
            if (offset > 0) {
                current.setRequestProperty("Range", "bytes=$offset-")
                current.setRequestProperty("If-Range", validator)
            }
            // The scheduler can change the assignment while opening the connection.
            if (!permitted(network, task)) throw OfflineTransferNetwork()
            val code = current.responseCode
            if (code in listOf(301, 302, 303, 307, 308)) {
                val location = current.getHeaderField("Location") ?: throw IOException("redirect")
                if (redirect == 6) throw IOException("redirect limit")
                url = URL(url, location)
                current.disconnect()
                continue
            }
            break
        }
        val current = response ?: throw IOException("connection")
        checkActive()
        if (!permitted(network, task)) throw OfflineTransferNetwork()
        val code = current.responseCode
        if (code == 404 || code == 410) throw OfflineTransferMissing()
        if (code == 416) {
            // A full local package was already checked before GET; a shorter
            // package cannot be accepted merely because a server returns 416.
            reset(file, partial)
            throw IOException("range rejected")
        }
        if (code != 200 && code != 206) throw IOException("http")
        val encoding = current.getHeaderField("Content-Encoding")
        if (!encoding.isNullOrEmpty() && !encoding.equals("identity", true)) throw OfflineTransferBadPackage()
        val length = current.contentLengthLong
        if (code == 206) {
            if (!OfflineModelPolicy.validRange(current.getHeaderField("Content-Range"), offset, file.spec.bytes, length)) {
                reset(file, partial)
                throw OfflineTransferBadPackage()
            }
            val receivedEtag = current.getHeaderField("ETag")
            val receivedModified = current.getHeaderField("Last-Modified")
            if (offset > 0 && ((file.etag.isNotEmpty() && receivedEtag != null && receivedEtag != file.etag) ||
                    (file.etag.isEmpty() && file.modified.isNotEmpty() && receivedModified != null && receivedModified != file.modified))) {
                reset(file, partial)
                throw OfflineTransferBadPackage()
            }
        } else {
            // An If-Range mismatch is a complete replacement response, never an append.
            offset = 0
            if (length >= 0 && length != file.spec.bytes) throw OfflineTransferBadPackage()
        }
        if (partial.parentFile!!.usableSpace < file.spec.bytes - offset + RESERVE) throw OfflineTransferStorage()
        RandomAccessFile(partial, "rw").use { output ->
            if (code == 200) {
                output.setLength(0)
                output.fd.sync()
            }
            output.seek(offset)
            // Persist new validators only after a replacement response has
            // durably discarded the old bytes, including across process death.
            models.update(token) {
                file.etag = OfflineModelPolicy.strongEtag(current.getHeaderField("ETag")) ?: ""
                file.modified = current.getHeaderField("Last-Modified") ?: ""
            }
            current.inputStream.use { input ->
                val buffer = ByteArray(128 * 1024)
                var position = offset
                while (true) {
                    checkActive()
                    if (!permitted(network, task)) throw OfflineTransferNetwork()
                    val count = input.read(buffer)
                    if (count < 0) break
                    checkActive()
                    if (!permitted(network, task)) throw OfflineTransferNetwork()
                    if (position + count > file.spec.bytes) throw OfflineTransferBadPackage()
                    if (partial.parentFile!!.usableSpace < count + RESERVE) throw OfflineTransferStorage()
                    try { output.write(buffer, 0, count) } catch (_: IOException) { throw OfflineTransferStorage() }
                    position += count
                    if (System.currentTimeMillis() - lastProgress >= 1000) {
                        output.fd.sync()
                        models.update(token) { it.state = "downloading" }
                        lastProgress = System.currentTimeMillis()
                    }
                }
            }
            output.fd.sync()
        }
    }
}
