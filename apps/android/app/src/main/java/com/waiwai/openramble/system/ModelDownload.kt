package com.waiwai.openramble.system

import com.waiwai.openramble.model.ModelFileSpec
import com.waiwai.openramble.model.ModelManifest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

/** The whole download arrived and is not the pinned model: wrong size or wrong checksum. */
class ModelDamagedException(message: String) : IOException(message)

/** The server was reached and did not send the model. */
class ServerRefusedException(code: Int) : IOException("Server returned HTTP $code")

/**
 * The ONE file in OpenRamble for Android permitted to access the network.
 * Enforced by `scripts/check-network-surface.sh`.
 *
 * Downloads the pinned voice model over HTTPS from Hugging Face (falling back
 * to GitHub Releases), supports HTTP Range resume, verifies every byte against the
 * manifest's SHA-256 checksum, and installs atomically.
 */
object ModelDownload {
    private const val CONNECT_TIMEOUT_MS = 20_000
    private const val READ_TIMEOUT_MS = 30_000
    private const val MAX_REDIRECTS = 8
    private const val BUFFER_BYTES = 64 * 1024

    suspend fun downloadAndVerify(
        manifest: ModelManifest,
        modelsRoot: File,
        onProgress: (received: Long, total: Long) -> Unit,
        onVerifying: () -> Unit,
    ): File = withContext(Dispatchers.IO) {
        val readyMarker = manifest.readyMarker(modelsRoot)
        val stagingDir = manifest.stagingDir(modelsRoot)
        stagingDir.mkdirs()

        val allAlreadyValid = manifest.files.all { spec ->
            val target = manifest.fileFor(modelsRoot, spec)
            target.exists() && target.length() == spec.byteCount
        }
        if (allAlreadyValid) {
            onVerifying()
            if (manifest.files.all { spec -> verifySha256(manifest.fileFor(modelsRoot, spec), spec.sha256) }) {
                writeReadyMarker(readyMarker, manifest)
                return@withContext manifest.modelFile(modelsRoot)
            }
            for (spec in manifest.files) {
                manifest.fileFor(modelsRoot, spec).delete()
            }
        }

        val manifestTotal = manifest.totalBytes
        var completedBytes = 0L
        val stagedPairs = mutableListOf<Pair<File, File>>()

        for (spec in manifest.files) {
            val partFile = File(stagingDir, "${spec.path}.part")
            partFile.parentFile?.mkdirs()
            val urls = manifest.urlsFor(spec)
            var lastError: Throwable? = null
            val baseOffset = completedBytes

            for (urlString in urls) {
                currentCoroutineContext().ensureActive()
                try {
                    downloadWithResume(urlString, partFile, spec) { fileReceived, _ ->
                        onProgress(baseOffset + fileReceived, manifestTotal)
                    }
                    lastError = null
                    break
                } catch (c: CancellationException) {
                    throw c
                } catch (t: Throwable) {
                    lastError = t
                }
            }

            if (lastError != null) {
                throw lastError
            }

            onVerifying()
            if (partFile.length() != spec.byteCount) {
                partFile.delete()
                throw ModelDamagedException("Downloaded model size did not match (${partFile.length()} of ${spec.byteCount} bytes).")
            }
            if (!verifySha256(partFile, spec.sha256)) {
                partFile.delete()
                throw ModelDamagedException("The downloaded voice model failed integrity verification.")
            }

            stagedPairs += partFile to manifest.fileFor(modelsRoot, spec)
            completedBytes += spec.byteCount
        }

        for ((partFile, finalFile) in stagedPairs) {
            finalFile.parentFile?.mkdirs()
            if (finalFile.exists()) finalFile.delete()
            if (!partFile.renameTo(finalFile)) {
                partFile.copyTo(finalFile, overwrite = true)
                partFile.delete()
            }
        }
        writeReadyMarker(readyMarker, manifest)
        stagingDir.deleteRecursively()
        manifest.modelFile(modelsRoot)
    }

    private suspend fun downloadWithResume(
        urlString: String,
        partFile: File,
        spec: ModelFileSpec,
        onProgress: (received: Long, total: Long) -> Unit,
    ) {
        var existingBytes = if (partFile.exists()) partFile.length() else 0L
        if (existingBytes > spec.byteCount) {
            partFile.delete()
            existingBytes = 0L
        }
        if (existingBytes == spec.byteCount) {
            onProgress(existingBytes, spec.byteCount)
            return
        }

        val connection = openHttpsFollowingRedirects(urlString, existingBytes)
        try {
            val code = connection.responseCode
            val append = when (code) {
                HttpURLConnection.HTTP_PARTIAL -> existingBytes > 0L
                HttpURLConnection.HTTP_OK -> {
                    if (existingBytes > 0L) {
                        partFile.delete()
                        existingBytes = 0L
                    }
                    false
                }
                else -> throw ServerRefusedException(code)
            }

            var received = existingBytes
            onProgress(received, spec.byteCount)

            connection.inputStream.use { input ->
                FileOutputStream(partFile, append).use { output ->
                    val buffer = ByteArray(BUFFER_BYTES)
                    var lastReportMs = 0L
                    while (true) {
                        currentCoroutineContext().ensureActive()
                        val read = input.read(buffer)
                        if (read == -1) break
                        received += read
                        if (received > spec.byteCount) {
                            throw IOException("Model download exceeded expected size.")
                        }
                        output.write(buffer, 0, read)
                        val now = System.currentTimeMillis()
                        if (now - lastReportMs >= 120L || received == spec.byteCount) {
                            lastReportMs = now
                            onProgress(received, spec.byteCount)
                        }
                    }
                    output.fd.sync()
                }
            }
        } finally {
            connection.disconnect()
        }
    }

    private fun openHttpsFollowingRedirects(initialUrl: String, rangeStart: Long): HttpURLConnection {
        var current = initialUrl
        for (hop in 0..MAX_REDIRECTS) {
            val url = URL(current)
            if (!url.protocol.equals("https", ignoreCase = true)) {
                throw IOException("Refusing non-HTTPS model URL.")
            }
            val conn = (url.openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = false
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                setRequestProperty("User-Agent", "OpenRamble-Android")
                if (rangeStart > 0L) {
                    setRequestProperty("Range", "bytes=$rangeStart-")
                }
            }
            val code = conn.responseCode
            if (code == HttpURLConnection.HTTP_MOVED_PERM ||
                code == HttpURLConnection.HTTP_MOVED_TEMP ||
                code == HttpURLConnection.HTTP_SEE_OTHER ||
                code == 307 ||
                code == 308
            ) {
                val location = conn.getHeaderField("Location")
                conn.disconnect()
                if (location.isNullOrBlank()) {
                    throw IOException("Redirect without Location header.")
                }
                current = URL(url, location).toString()
                continue
            }
            return conn
        }
        throw IOException("Too many redirects while downloading voice model.")
    }

    suspend fun verifySha256(file: File, expectedHex: String): Boolean = withContext(Dispatchers.IO) {
        if (!file.exists()) return@withContext false
        val digest = MessageDigest.getInstance("SHA-256")
        val buf = ByteArray(128 * 1024)
        FileInputStream(file).use { input ->
            while (true) {
                currentCoroutineContext().ensureActive()
                val n = input.read(buf)
                if (n == -1) break
                digest.update(buf, 0, n)
            }
        }
        val actual = digest.digest().joinToString("") { "%02x".format(it) }
        actual.equals(expectedHex, ignoreCase = true)
    }

    private fun writeReadyMarker(marker: File, manifest: ModelManifest) {
        marker.parentFile?.mkdirs()
        marker.writeText(
            """{"modelID":"${manifest.modelID}","revision":"${manifest.revision}","verifiedAtMs":${System.currentTimeMillis()}}""",
        )
    }
}
