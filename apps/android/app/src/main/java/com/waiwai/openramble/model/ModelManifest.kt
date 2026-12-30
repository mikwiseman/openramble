package com.waiwai.openramble.model

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File

@Serializable
data class ModelFileSpec(
    val path: String,
    val byteCount: Long,
    val sha256: String,
)

@Serializable
data class ModelMirrorSpec(
    val repository: String,
    val releaseTag: String,
)

@Serializable
data class ModelManifest(
    val modelID: String,
    val repository: String,
    val revision: String,
    val runtimeVersion: String = "",
    val quantization: String = "",
    val license: String = "",
    val files: List<ModelFileSpec>,
    val mirror: ModelMirrorSpec? = null,
) {
    /** Follows the words “Speech model”, which the screen says in its own language. */
    val version: String
        get() = when {
            modelID.contains("v5-2", ignoreCase = true) || modelID.contains("v5.2", ignoreCase = true) -> "v5.2"
            modelID.contains("v5-1", ignoreCase = true) -> "v5.1"
            modelID.contains("v5", ignoreCase = true) -> "v5"
            modelID.contains("v4", ignoreCase = true) -> "v4"
            modelID.contains("v3", ignoreCase = true) -> "v3"
            else -> ""
        }

    val totalBytes: Long
        get() = files.sumOf { it.byteCount }

    val primaryFile: ModelFileSpec
        get() = files.first()

    /**
     * Download URLs in preference order: Hugging Face first (global CDN,
     * matches macOS/iOS/desktop), then GitHub Releases mirror as fallback.
     */
    fun urlsFor(file: ModelFileSpec): List<String> {
        val out = mutableListOf<String>()
        out += "https://huggingface.co/$repository/resolve/$revision/${file.path}"
        mirror?.let { m ->
            out += "https://github.com/${m.repository}/releases/download/${m.releaseTag}/${file.path}"
        }
        return out
    }

    fun fileFor(rootDir: File, file: ModelFileSpec): File =
        File(File(File(rootDir, modelID), revision), file.path)

    fun modelFile(rootDir: File): File =
        fileFor(rootDir, primaryFile)

    fun readyMarker(rootDir: File): File =
        File(File(File(rootDir, modelID), revision), ".ready.json")

    fun stagingDir(rootDir: File): File =
        File(File(rootDir, ".staging"), "$modelID-$revision")

    fun validate() {
        require(modelID.isNotBlank()) { "modelID must not be blank" }
        require(files.isNotEmpty()) { "manifest must contain at least one file" }
        for (file in files) {
            require(isSafeRelativePath(file.path)) { "unsafe model file path: ${file.path}" }
            require(file.byteCount > 0L) { "non-positive byteCount for ${file.path}" }
            require(SHA256_REGEX.matches(file.sha256)) { "malformed sha256 for ${file.path}" }
        }
    }

    companion object {
        private val SHA256_REGEX = Regex("^[0-9a-fA-F]{64}$")
        private val json = Json { ignoreUnknownKeys = true }

        fun parse(rawJson: String): ModelManifest {
            val parsed = json.decodeFromString<ModelManifest>(rawJson)
            parsed.validate()
            return parsed
        }

        /**
         * Parses one or more fallback manifests from a bundled JSON asset
         * (either a JSON array ordered newest-first or a single manifest object).
         */
        fun parseList(rawJson: String): List<ModelManifest> {
            val trimmed = rawJson.trim()
            if (trimmed.isEmpty()) return emptyList()
            val list = if (trimmed.startsWith("[")) {
                json.decodeFromString<List<ModelManifest>>(trimmed)
            } else {
                listOf(json.decodeFromString<ModelManifest>(trimmed))
            }
            list.forEach { it.validate() }
            return list
        }

        fun isSafeRelativePath(path: String): Boolean {
            if (path.isBlank() || path.startsWith("/") || path.startsWith("\\") || path.contains("\\")) {
                return false
            }
            val segments = path.split("/")
            return segments.none { it.isEmpty() || it == "." || it == ".." }
        }
    }
}
