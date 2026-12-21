package com.waiwai.openramble.model

import com.waiwai.openramble.engine.NativeBridge
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.text.Normalizer
import java.util.Locale
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.roundToLong
import kotlin.math.sqrt

@Serializable
data class RecallWordSpan(
    val text: String,
    @SerialName("t0_ms")
    val t0Ms: Long,
    @SerialName("t1_ms")
    val t1Ms: Long,
)

@Serializable
data class RecallDocumentInput(
    val id: String,
    val title: String,
    val kind: String = "ramble",
    @SerialName("created_at_ms")
    val createdAtMs: Long,
    val text: String,
    val words: List<RecallWordSpan> = emptyList(),
    val speaker: String? = null,
    val tags: List<String> = emptyList(),
)

@Serializable
data class RecallCitation(
    @SerialName("document_id")
    val documentId: String,
    @SerialName("document_title")
    val documentTitle: String,
    @SerialName("t0_ms")
    val t0Ms: Long,
    @SerialName("t1_ms")
    val t1Ms: Long,
    @SerialName("timestamp_label")
    val timestampLabel: String,
    val snippet: String,
    val score: Float,
    @SerialName("lexical_score")
    val lexicalScore: Float = 0f,
    @SerialName("semantic_score")
    val semanticScore: Float = 0f,
)

@Serializable
data class RecallResponse(
    val query: String,
    val answer: String,
    val citations: List<RecallCitation>,
    @SerialName("matched_documents")
    val matchedDocuments: Int,
)

/**
 * Offline hybrid BM25 + hashed n-gram semantic recall engine (#22).
 *
 * Delegates to `core/ramble-recall` via JNI when the native library is loaded
 * on Android, with a faithful pure-Kotlin mirror for JVM tests and instant fallback.
 * Never indexes or returns Voice-Lock-suppressed takes.
 */
object LocalRambleRecall {
    private const val BM25_K1 = 1.5f
    private const val BM25_B = 0.75f
    private const val MAX_WORDS_PER_PASSAGE = 36
    private const val MIN_SEMANTIC_ONLY_SCORE = 0.24f
    private const val MIN_HYBRID_SCORE = 0.08f
    private const val VECTOR_DIM = 256

    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    }

    fun formatTimestampMs(ms: Long): String {
        val totalSecs = ms.coerceAtLeast(0L) / 1_000L
        val mins = totalSecs / 60L
        val secs = totalSecs % 60L
        return String.format(Locale.ROOT, "[%02d:%02d]", mins, secs)
    }

    fun ask(
        takes: List<Take>,
        query: String,
        limit: Int = 5,
        useNative: Boolean = true,
    ): RecallResponse {
        val cleanQuery = query.trim()
        if (cleanQuery.isEmpty() || limit <= 0) {
            return RecallResponse(cleanQuery, "", emptyList(), 0)
        }
        val docs = takes
            .filter { it.state == TakeState.WRITTEN && !it.voiceLockSuppressed && it.text.isNotBlank() }
            .map { take ->
                val title = take.text.trim().lineSequence().firstOrNull().orEmpty().take(48)
                RecallDocumentInput(
                    id = take.id,
                    title = title,
                    kind = "ramble",
                    createdAtMs = take.createdAtMs,
                    text = take.cleanVerbatimText(),
                    words = take.words.map { w ->
                        RecallWordSpan(
                            text = w.text,
                            t0Ms = (w.startSec * 1_000.0).roundToLong().coerceAtLeast(0L),
                            t1Ms = (w.endSec * 1_000.0).roundToLong().coerceAtLeast(0L),
                        )
                    },
                )
            }
        if (docs.isEmpty()) {
            return RecallResponse(cleanQuery, "", emptyList(), 0)
        }
        if (useNative) {
            val nativeJson = runCatching {
                NativeBridge.recallQueryJson(json.encodeToString(docs), cleanQuery, limit)
            }.getOrNull()
            if (nativeJson != null) {
                runCatching { return json.decodeFromString<RecallResponse>(nativeJson) }
            }
        }
        return searchKotlin(docs, cleanQuery, limit)
    }

    private data class Passage(
        val docId: String,
        val docTitle: String,
        val t0Ms: Long,
        val t1Ms: Long,
        val snippet: String,
        val tokens: List<String>,
        val termFreqs: Map<String, Int>,
        val vector: FloatArray,
    )

    private fun searchKotlin(docs: List<RecallDocumentInput>, query: String, limit: Int): RecallResponse {
        val queryTokens = tokenize(query)
        if (queryTokens.isEmpty()) return RecallResponse(query, "", emptyList(), 0)

        val passages = docs.flatMap { buildPassages(it) }
        if (passages.isEmpty()) return RecallResponse(query, "", emptyList(), 0)

        val nDocs = passages.size.toFloat()
        val avgDl = max(1f, passages.sumOf { it.tokens.size }.toFloat() / max(1f, nDocs))
        val uniqueQ = queryTokens.distinct()

        val dfMap = HashMap<String, Int>()
        for (qtok in uniqueQ) {
            val df = passages.count { p ->
                if (qtok in p.termFreqs) {
                    true
                } else if (qtok.length >= 3) {
                    p.termFreqs.keys.any { dtok ->
                        dtok.startsWith(qtok) || (qtok.length >= 4 && dtok.length >= 4 && qtok.startsWith(dtok))
                    }
                } else {
                    false
                }
            }
            dfMap[qtok] = df
        }

        val queryVec = embedTokens(queryTokens)
        val scored = mutableListOf<RecallCitation>()

        for (passage in passages) {
            val dl = max(1, passage.tokens.size).toFloat()
            var bm25 = 0f
            for (qtok in uniqueQ) {
                val df = (dfMap[qtok] ?: 0).toFloat()
                val idf = max(0.1f, ln(((nDocs - df + 0.5f) / (df + 0.5f) + 1.0f).toDouble()).toFloat())
                var effectiveTf = (passage.termFreqs[qtok] ?: 0).toFloat()
                if (effectiveTf == 0f && qtok.length >= 3) {
                    val prefixHits = passage.termFreqs.entries
                        .filter { (dtok, _) ->
                            dtok.startsWith(qtok) ||
                                (qtok.length >= 4 && dtok.length >= 4 && qtok.startsWith(dtok)) ||
                                commonPrefixLength(qtok, dtok) >= 5
                        }
                        .sumOf { it.value }
                    if (prefixHits > 0) effectiveTf = prefixHits * 0.75f
                }
                if (effectiveTf > 0f) {
                    val denom = effectiveTf + BM25_K1 * (1f - BM25_B + BM25_B * (dl / avgDl))
                    bm25 += idf * (effectiveTf * (BM25_K1 + 1f)) / denom
                }
            }

            val semantic = cosineSimilarity(queryVec, passage.vector)
            val bm25Norm = if (bm25 > 0f) bm25 / (bm25 + 1.8f) else 0f
            val hybrid = 0.62f * bm25Norm + 0.38f * semantic

            if ((bm25 > 0f || semantic >= MIN_SEMANTIC_ONLY_SCORE) && hybrid >= MIN_HYBRID_SCORE) {
                scored.add(
                    RecallCitation(
                        documentId = passage.docId,
                        documentTitle = passage.docTitle,
                        t0Ms = passage.t0Ms,
                        t1Ms = passage.t1Ms,
                        timestampLabel = formatTimestampMs(passage.t0Ms),
                        snippet = passage.snippet,
                        score = hybrid,
                        lexicalScore = bm25,
                        semanticScore = semantic,
                    ),
                )
            }
        }

        scored.sortWith(compareByDescending<RecallCitation> { it.score }.thenBy { it.documentId }.thenBy { it.t0Ms })
        val matchedDocs = scored.map { it.documentId }.toSet().size
        val top = scored.take(limit)
        return RecallResponse(
            query = query,
            answer = synthesizeAnswer(top),
            citations = top,
            matchedDocuments = matchedDocs,
        )
    }

    private fun buildPassages(doc: RecallDocumentInput): List<Passage> {
        val rawChunks = mutableListOf<Triple<String, Long, Long>>()
        if (doc.words.isNotEmpty()) {
            var start = 0
            for (i in doc.words.indices) {
                val len = i - start + 1
                val atEnd = i + 1 == doc.words.size
                if (endsSentence(doc.words[i].text) || len >= MAX_WORDS_PER_PASSAGE || atEnd) {
                    val slice = doc.words.subList(start, i + 1)
                    val snippet = slice.map { it.text.trim() }.filter { it.isNotEmpty() }.joinToString(" ")
                    if (snippet.isNotEmpty()) {
                        rawChunks.add(Triple(snippet, slice.first().t0Ms, slice.last().t1Ms))
                    }
                    start = i + 1
                }
            }
        } else {
            val words = doc.text.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
            val current = mutableListOf<String>()
            for (w in words) {
                current.add(w)
                if (endsSentence(w) || current.size >= MAX_WORDS_PER_PASSAGE) {
                    rawChunks.add(Triple(current.joinToString(" "), 0L, 0L))
                    current.clear()
                }
            }
            if (current.isNotEmpty()) rawChunks.add(Triple(current.joinToString(" "), 0L, 0L))
        }
        if (rawChunks.isEmpty() && doc.text.isNotBlank()) {
            rawChunks.add(Triple(doc.text.trim(), 0L, 0L))
        }
        val titleTokens = tokenize(doc.title)
        return rawChunks.map { (snippet, t0, t1) ->
            val snipTokens = tokenize(snippet)
            val searchTokens = snipTokens + titleTokens
            val tf = HashMap<String, Int>()
            for (t in searchTokens) tf[t] = (tf[t] ?: 0) + 1
            Passage(
                docId = doc.id,
                docTitle = doc.title,
                t0Ms = t0,
                t1Ms = t1,
                snippet = snippet,
                tokens = searchTokens,
                termFreqs = tf,
                vector = embedTokens(searchTokens),
            )
        }
    }

    private fun endsSentence(word: String): Boolean {
        val trimmed = word.trimEnd('"', '\'', ')', ']', '»', '”')
        return trimmed.endsWith('.') || trimmed.endsWith('!') || trimmed.endsWith('?') || trimmed.endsWith('…')
    }

    private fun commonPrefixLength(a: String, b: String): Int {
        val n = minOf(a.length, b.length)
        var i = 0
        while (i < n && a[i] == b[i]) i++
        return i
    }

    private val stopWords = setOf(
        "the", "and", "for", "with", "that", "this", "from", "are", "was", "were",
        "have", "has", "had", "what", "when", "where", "which", "who", "how", "why",
        "did", "does", "do", "we", "you", "they", "our", "your", "about", "into",
        "on", "in", "at", "to", "of", "is", "it", "be", "or", "by", "as", "an", "a",
    )

    private fun tokenize(text: String): List<String> {
        val normalized = Normalizer.normalize(text.lowercase(Locale.ROOT), Normalizer.Form.NFD)
            .replace(Regex("\\p{Mn}+"), "")
            .replace('ё', 'е')
            .replace('ς', 'σ')
        val out = mutableListOf<String>()
        val cur = StringBuilder()
        for (ch in normalized) {
            if (ch.isLetterOrDigit()) {
                cur.append(ch)
            } else if (cur.isNotEmpty()) {
                val tok = cur.toString()
                if (tok.length >= 2 && tok !in stopWords) out.add(tok)
                cur.setLength(0)
            }
        }
        if (cur.isNotEmpty()) {
            val tok = cur.toString()
            if (tok.length >= 2 && tok !in stopWords) out.add(tok)
        }
        return out
    }

    private fun fnv1a(s: String): Int {
        var h = 0x811c9dc5.toInt()
        for (ch in s) {
            h = h xor ch.code
            h *= 0x01000193
        }
        return h
    }

    private fun embedTokens(tokens: List<String>): FloatArray {
        val vec = FloatArray(VECTOR_DIM)
        for (tok in tokens) {
            addFeature(vec, "w:$tok", 1.5f)
            if (tok.length >= 3) {
                val padded = "^$tok$"
                for (i in 0..padded.length - 3) {
                    addFeature(vec, padded.substring(i, i + 3), 0.7f)
                }
            }
        }
        var normSq = 0.0
        for (v in vec) normSq += (v * v).toDouble()
        val norm = sqrt(normSq).toFloat()
        if (norm > 1e-6f) {
            for (i in vec.indices) vec[i] /= norm
        }
        return vec
    }

    private fun addFeature(vec: FloatArray, feat: String, weight: Float) {
        val h = fnv1a(feat)
        val bucket = (h ushr 1) % VECTOR_DIM
        val sign = if ((h and 1) == 0) 1f else -1f
        vec[bucket] += sign * weight
    }

    private fun cosineSimilarity(a: FloatArray, b: FloatArray): Float {
        var dot = 0f
        for (i in a.indices) dot += a[i] * b[i]
        return dot.coerceIn(0f, 1f)
    }

    private fun synthesizeAnswer(citations: List<RecallCitation>): String {
        if (citations.isEmpty()) return ""
        val parts = mutableListOf<String>()
        val seen = HashSet<String>()
        for (c in citations.take(3)) {
            val trimmed = c.snippet.trim()
            if (trimmed.isEmpty()) continue
            if (!seen.add(trimmed.lowercase(Locale.ROOT))) continue
            val body = trimmed.trimEnd('.', '!', '?')
            val punct = when {
                trimmed.endsWith('?') -> '?'
                trimmed.endsWith('!') -> '!'
                else -> '.'
            }
            parts.add("$body ${c.timestampLabel}$punct")
        }
        return parts.joinToString(" ")
    }
}
