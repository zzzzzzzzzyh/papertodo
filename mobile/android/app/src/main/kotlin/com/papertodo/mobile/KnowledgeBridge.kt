package com.papertodo.mobile

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.content.Context
import android.icu.text.BreakIterator
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import android.util.Base64
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.nio.ByteBuffer
import java.nio.LongBuffer
import java.security.KeyStore
import java.security.MessageDigest
import java.text.Normalizer
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlin.math.sqrt

private data class ModelFile(val name: String, val remote: String, val size: Long, val sha256: String)
private const val MODEL_REVISION = "75c43b069aac4d136ba6bc1122f995fedcfd2781"
private const val PREPROCESS_VERSION = "wordpiece-nfkc-cls-v1"
private const val QUERY_PREFIX = "为这个句子生成表示以用于检索相关文章："
private val modelFiles = listOf(
    ModelFile("model.onnx", "resolve/$MODEL_REVISION/onnx/model_int8.onnx", 23903394,
        "b9837c19ce154ff0726d398ee77abbc03a7faf0476c6f93016c84e531be7ebb5"),
    ModelFile("vocab.txt", "raw/$MODEL_REVISION/vocab.txt", 109540,
        "45bbac6b341c319adc98a532532882e91a9cefc0329aa57bac9ae761c27b291c")
)

internal class KnowledgeBridge(context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "com.papertodo.mobile/knowledge")
    private val main = Handler(Looper.getMainLooper())
    private val work = Executors.newSingleThreadScheduledExecutor()
    private val modelEpoch = AtomicLong(0)
    private val queryEpoch = AtomicLong(0)
    private val root = File(context.noBackupFilesDir, "knowledge")
    private val models = File(root, "models")
    private val active = AtomicFile(File(models, "active"))
    private val settings = AtomicFile(File(root, "settings.json"))
    private val secret = AtomicFile(File(root, "secret.json"))
    private val vectors = File(root, "vectors")
    private var model: BgeSession? = null
    private var idleRelease: java.util.concurrent.ScheduledFuture<*>? = null
    private var checkedPath: String? = null
    private var currentPaper: String? = null
    private var indexed = mutableMapOf<String, IndexedNode>()
    private var expectedKeys: Map<*, *> = emptyMap<String, String>()
    @Volatile private var foreground = true
    @Volatile private var enabled = false
    @Volatile private var connection: HttpURLConnection? = null

    init {
        root.mkdirs()
        channel.setMethodCallHandler { call, result ->
            val argument = call.arguments
            when (call.method) {
                "cancelModel" -> { cancelModel(); result.success(null) }
                "cancelQuery" -> { queryEpoch.incrementAndGet(); result.success(null) }
                "modelEnabled" -> {
                    enabled = argument == true
                    if (!enabled) releaseModel()
                    result.success(null)
                }
                "readSetting" -> submit(result) {
                    readJson(settings).optString(argument as String).ifEmpty { null }
                }
                "writeSetting" -> submit(result) {
                    val values = argument as List<*>
                    val saved = readJson(settings)
                    if (values[1] == null) saved.remove(values[0] as String)
                    else saved.put(values[0] as String, values[1] as String)
                    writeAtomic(settings, saved.toString().toByteArray())
                    null
                }
                "readKey" -> submit(result) { readSecret(argument as String) }
                "writeKey" -> submit(result) {
                    val values = argument as List<*>
                    writeSecret(values[0] as String, values[1] as String)
                    null
                }
                "modelStatus" -> submit(result) { modelPath()?.let(::validModel) == true }
                "downloadModel" -> {
                    val epoch = modelEpoch.incrementAndGet()
                    submit(result) { install(epoch); true }
                }
                "uninstallModel" -> {
                    cancelModel()
                    submit(result) {
                        release()
                        models.deleteRecursively()
                        vectors.deleteRecursively()
                        checkedPath = null
                        indexed.clear()
                        currentPaper = null
                        null
                    }
                }
                "prepareIndex" -> submit(result) {
                    val values = argument as Map<*, *>
                    prepare(values["paper"] as String, values["keys"] as Map<*, *>)
                    null
                }
                "sweepIndex" -> submit(result) {
                    val papers = (argument as List<*>).filterIsInstance<String>().toSet()
                    val paper = currentPaper
                    if (paper == null || paper !in papers) {
                        currentPaper = null
                        expectedKeys = emptyMap<String, String>()
                        indexed.clear()
                    }
                    val keys = papers.mapTo(mutableSetOf(), ::sha)
                    vectors.listFiles()?.filter { it.name !in keys }?.forEach { it.deleteRecursively() }
                    null
                }
                "index" -> {
                    val revision = queryEpoch.get()
                    submit(result) {
                        val values = argument as Map<*, *>
                        index(values["paper"] as String, values["nodes"] as List<*>, revision)
                    }
                }
                "rank" -> {
                    val revision = queryEpoch.incrementAndGet()
                    submit(result) {
                        rank(argument as Map<*, *>, revision)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun submit(result: MethodChannel.Result, task: () -> Any?) {
        work.execute {
            try {
                val response = task()
                main.post { result.success(response) }
            } catch (_: InterruptedException) {
                main.post { result.error("cancelled", null, null) }
            } catch (_: Exception) {
                main.post { result.error("knowledge_operation_failed", null, null) }
            } catch (_: LinkageError) {
                main.post { result.error("knowledge_runtime_unavailable", null, null) }
            }
        }
    }

    fun setForeground(value: Boolean) {
        foreground = value
        if (!value) queryEpoch.incrementAndGet()
    }

    fun releaseModel() {
        queryEpoch.incrementAndGet()
        work.execute { release() }
    }

    fun close() {
        cancelModel()
        channel.setMethodCallHandler(null)
        releaseModel()
        work.shutdown()
    }

    private fun cancelModel() {
        modelEpoch.incrementAndGet()
        connection?.disconnect()
    }

    private fun checkDownload(epoch: Long) {
        if (epoch != modelEpoch.get()) throw InterruptedException()
    }

    private fun modelPath(): File? {
        if (!active.baseFile.isFile) return null
        val name = active.readFully().toString(Charsets.UTF_8)
        if (!name.startsWith("$MODEL_REVISION-") || !name.all { it.isLetterOrDigit() || it == '-' }) return null
        return File(models, name).takeIf { it.isDirectory }
    }

    private fun verify(path: File, manifest: ModelFile): Boolean {
        if (path.length() != manifest.size) return false
        val digest = MessageDigest.getInstance("SHA-256")
        path.inputStream().buffered().use { stream ->
            val buffer = ByteArray(32 * 1024)
            while (true) {
                val count = stream.read(buffer)
                if (count < 0) break
                digest.update(buffer, 0, count)
            }
        }
        return hex(digest.digest()) == manifest.sha256
    }

    private fun validModel(directory: File): Boolean {
        if (checkedPath == directory.path && modelFiles.all { File(directory, it.name).length() == it.size }) return true
        val verified = modelFiles.all { verify(File(directory, it.name), it) }
        checkedPath = directory.path.takeIf { verified }
        return verified
    }

    private fun install(epoch: Long) {
        models.mkdirs()
        models.listFiles()?.filter { it.name.startsWith(".download-") }?.forEach { it.deleteRecursively() }
        val staging = File(models, ".download-${UUID.randomUUID()}").apply { mkdirs() }
        val installed = File(models, "$MODEL_REVISION-${UUID.randomUUID()}")
        release()
        try {
            var downloaded = 0L
            val total = modelFiles.sumOf { it.size }
            for (manifest in modelFiles) {
                checkDownload(epoch)
                val file = File(staging, manifest.name)
                val http = URL("https://huggingface.co/Xenova/bge-small-zh-v1.5/${manifest.remote}")
                    .openConnection() as HttpURLConnection
                connection = http
                try {
                    http.connectTimeout = 15000
                    http.readTimeout = 15000
                    if (http.responseCode != 200 || !http.url.protocol.equals("https", ignoreCase = true)) {
                        throw IOException("Unexpected model response")
                    }
                    http.inputStream.use { input ->
                        file.outputStream().use { output ->
                            val buffer = ByteArray(32 * 1024)
                            var size = 0L
                            var progress = -1
                            while (true) {
                                checkDownload(epoch)
                                val count = input.read(buffer)
                                if (count < 0) break
                                size += count
                                if (size > manifest.size) throw IOException("Unexpected model size")
                                output.write(buffer, 0, count)
                                val percent = (((downloaded + size) * 100) / total).toInt()
                                if (progress != percent) {
                                    progress = percent
                                    main.post { channel.invokeMethod("downloadProgress", percent) }
                                }
                            }
                            output.fd.sync()
                        }
                    }
                } finally { connection = null; http.disconnect() }
                if (!verify(file, manifest)) throw IOException("Model integrity check failed")
                downloaded += manifest.size
            }
            BgeSession(staging).use { trial ->
                check(trial.embed(listOf(trial.tokens("用于检索的样例 C++"))).single().any { it != 0f })
            }
            checkDownload(epoch)
            if (!staging.renameTo(installed)) throw IOException("Cannot activate model")
            try {
                checkDownload(epoch)
                writeAtomic(active, installed.name.toByteArray())
            } catch (failure: Exception) {
                installed.deleteRecursively()
                throw failure
            }
            checkedPath = installed.path
            models.listFiles()?.filter { it.isDirectory && it != installed }?.forEach { it.deleteRecursively() }
        } finally {
            staging.deleteRecursively()
        }
        scheduleRelease()
    }

    private fun release() {
        idleRelease?.cancel(false)
        model?.close()
        model = null
    }

    private fun scheduleRelease() {
        idleRelease?.cancel(false)
        idleRelease = work.schedule(::release, 90, TimeUnit.SECONDS)
    }

    private fun session(): BgeSession {
        if (!enabled || !foreground) throw InterruptedException()
        val result = model ?: run {
            val directory = modelPath()?.takeIf(::validModel) ?: throw IOException("Model unavailable")
            BgeSession(directory).also { model = it }
        }
        scheduleRelease()
        return result
    }

    private fun prepare(paper: String, keys: Map<*, *>) {
        expectedKeys = keys
        if (currentPaper != paper) {
            currentPaper = paper
            indexed = mutableMapOf()
        } else indexed.entries.removeIf { (id, node) -> keys[id] != node.key }
        val folder = File(vectors, sha(paper))
        val directories = keys.keys.filterIsInstance<String>().mapTo(mutableSetOf(), ::sha)
        folder.listFiles()?.filter { it.name !in directories }?.forEach { it.deleteRecursively() }
    }

    private data class Segment(val snippet: String, val vector: FloatArray)
    private data class IndexedNode(val key: String, val segments: List<Segment>)
    private data class Request(val file: File, val snippet: String, val ids: IntArray)

    private fun index(paper: String, nodes: List<*>, revision: Long): Int {
        if (queryEpoch.get() != revision || paper != currentPaper || !enabled || !foreground) return 0
        val inference = session()
        var completed = 0
        for (raw in nodes) {
            if (queryEpoch.get() != revision || !enabled || !foreground) break
            val values = raw as List<*>
            val id = values[0] as String
            val nodeKey = values[1] as String
            if (expectedKeys[id] != nodeKey) break
            val dir = File(File(vectors, sha(paper)), sha(id))
            val requests = values.drop(2).filterIsInstance<String>().filter { it.isNotBlank() }.flatMap { text ->
                val ids = inference.tokens(text, limit = Int.MAX_VALUE)
                val characters = text.codePointCount(0, text.length)
                val starts = if (ids.isEmpty()) emptySequence() else
                    generateSequence(0) { previous -> (previous + 478).takeIf { previous + 510 < ids.size } }
                starts.map { start ->
                    val end = minOf(start + 510, ids.size)
                    val tokens = ids.copyOfRange(start, end)
                    val key = sha("$MODEL_REVISION|$PREPROCESS_VERSION|${tokens.joinToString(",")}")
                    val proportionalStart = (characters.toLong() * start / ids.size).toInt()
                    val snippetStart = text.offsetByCodePoints(0, proportionalStart)
                    val snippetEnd = text.offsetByCodePoints(snippetStart, minOf(characters - proportionalStart, 125))
                    Request(File(dir, key), text.substring(snippetStart, snippetEnd), tokens)
                }.toList()
            }
            val liveFiles = requests.mapTo(mutableSetOf()) { it.file.name }
            val loaded = mutableListOf<Segment>()
            for (batch in requests.chunked(4)) {
                if (queryEpoch.get() != revision || !enabled || !foreground) break
                val missing = mutableListOf<Request>()
                for (request in batch) {
                    val vector = readVector(request.file)
                    if (vector == null) missing.add(request)
                    else loaded.add(Segment(request.snippet, vector))
                }
                if (missing.isEmpty()) continue
                val predicted = inference.embed(missing.map { it.ids })
                if (queryEpoch.get() != revision || !enabled || !foreground) break
                dir.mkdirs()
                for ((request, vector) in missing.zip(predicted)) {
                    val bytes = ByteBuffer.allocate(512 * 4)
                    vector.forEach(bytes::putFloat)
                    writeAtomic(AtomicFile(request.file), bytes.array())
                    loaded.add(Segment(request.snippet, vector))
                }
            }
            if (loaded.size != requests.size) break
            indexed[id] = IndexedNode(nodeKey, loaded)
            dir.listFiles()?.filter { it.name !in liveFiles }?.forEach { it.delete() }
            completed++
        }
        scheduleRelease()
        return completed
    }

    private fun readVector(file: File): FloatArray? = try {
        if (file.length() != 512L * 4) null else {
            val buffer = ByteBuffer.wrap(file.readBytes())
            FloatArray(512) { buffer.float }.takeIf { values ->
                values.all { it.isFinite() } && values.sumOf { (it * it).toDouble() } in 0.98..1.02
            }
        }
    } catch (_: IOException) { null }

    private fun rank(arguments: Map<*, *>, revision: Long): List<Map<String, Any>> {
        if (!foreground || !enabled || queryEpoch.get() != revision ||
            currentPaper != arguments["paper"] || indexed.isEmpty()) return emptyList()
        val model = session()
        val vector = model.embed(listOf(model.tokens(QUERY_PREFIX + arguments["query"]))).single()
        val eligible = arguments["keys"] as Map<*, *>
        val matches = mutableListOf<Triple<String, Double, String>>()
        for ((id, node) in indexed) {
            if (queryEpoch.get() != revision || !foreground || !enabled) return emptyList()
            if (eligible[id] != node.key || id == arguments["exclude"]) continue
            var score = Double.NEGATIVE_INFINITY
            var snippet = ""
            for (segment in node.segments) {
                var similarity = 0.0
                for (i in vector.indices) similarity += vector[i] * segment.vector[i]
                if (similarity > score) { score = similarity; snippet = segment.snippet }
            }
            if (score.isFinite()) matches.add(Triple(id, score, snippet))
        }
        return matches.sortedWith(compareByDescending<Triple<String, Double, String>> { it.second }
            .thenBy { it.first }).take(30).map { (id, score, snippet) ->
            mapOf("id" to id, "score" to score, "snippet" to snippet)
        }
    }

    private fun readJson(file: AtomicFile) = if (file.baseFile.isFile)
        JSONObject(file.readFully().toString(Charsets.UTF_8)) else JSONObject()

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val name = "PaperTodoKnowledgeChat"
        (store.getKey(name, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(KeyGenParameterSpec.Builder(name, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        return generator.generateKey()
    }

    private fun writeSecret(scope: String, value: String) {
        if (value.isEmpty()) { secret.delete(); return }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        cipher.updateAAD(scope.toByteArray())
        val encrypted = cipher.doFinal(value.toByteArray())
        val json = JSONObject()
            .put("scope", sha(scope))
            .put("iv", Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
            .put("value", Base64.encodeToString(encrypted, Base64.NO_WRAP))
        writeAtomic(secret, json.toString().toByteArray())
    }

    private fun readSecret(scope: String): String {
        if (!secret.baseFile.isFile) return ""
        val json = readJson(secret)
        if (json.optString("scope") != sha(scope)) return ""
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, Base64.decode(json.getString("iv"), Base64.NO_WRAP)))
        cipher.updateAAD(scope.toByteArray())
        return cipher.doFinal(Base64.decode(json.getString("value"), Base64.NO_WRAP)).toString(Charsets.UTF_8)
    }
}

private fun writeAtomic(file: AtomicFile, bytes: ByteArray) {
    val output = file.startWrite()
    try {
        output.write(bytes)
        file.finishWrite(output)
    } catch (error: Exception) {
        file.failWrite(output)
        throw error
    }
}

private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it.toInt() and 0xff) }
private fun sha(value: String) = hex(MessageDigest.getInstance("SHA-256").digest(value.toByteArray()))

private class BgeSession(directory: File) : AutoCloseable {
    private val vocabulary = File(directory, "vocab.txt").readLines().withIndex().associate { it.value to it.index }
    private val cls = vocabulary.getValue("[CLS]")
    private val sep = vocabulary.getValue("[SEP]")
    private val unknown = vocabulary.getValue("[UNK]")
    private val environment = OrtEnvironment.getEnvironment()
    private val session: OrtSession = OrtSession.SessionOptions().use {
        it.setIntraOpNumThreads(2)
        it.setInterOpNumThreads(1)
        environment.createSession(File(directory, "model.onnx").path, it)
    }

    fun tokens(text: String, limit: Int = 510): IntArray {
        val clean = Normalizer.normalize(text, Normalizer.Form.NFKC)
        val words = mutableListOf<String>()
        val word = StringBuilder()
        fun flush() {
            if (word.isNotEmpty()) { words.add(word.toString()); word.clear() }
        }
        val iterator = clean.codePoints().iterator()
        while (iterator.hasNext()) {
            val cp = Character.toLowerCase(iterator.nextInt())
            val type = Character.getType(cp)
            if (cp in 0x09..0x0D || cp == 0x85 || Character.isSpaceChar(cp)) {
                flush()
            } else if (type == Character.CONTROL.toInt() || type == Character.FORMAT.toInt() || cp == 0xfffd) {
                continue
            } else if (isCjk(cp) || isPunctuation(cp, type)) {
                flush()
                words.add(String(Character.toChars(cp)))
            } else word.appendCodePoint(cp)
        }
        flush()
        val output = mutableListOf<Int>()
        val graphemes = BreakIterator.getCharacterInstance(Locale.ROOT)
        for (token in words) {
            if (output.size >= limit) break
            graphemes.setText(token)
            val boundaries = mutableListOf(graphemes.first())
            while (true) {
                val next = graphemes.next()
                if (next == BreakIterator.DONE) break
                boundaries.add(next)
            }
            if (boundaries.size > 101) { output.add(unknown); continue }
            val pieces = mutableListOf<Int>()
            var start = 0
            while (start < boundaries.lastIndex) {
                var end = boundaries.lastIndex
                var piece: Int? = null
                while (end > start) {
                    val textPiece = (if (start == 0) "" else "##") + token.substring(boundaries[start], boundaries[end])
                    piece = vocabulary[textPiece]
                    if (piece != null) break
                    end--
                }
                if (piece == null) { pieces.clear(); pieces.add(unknown); break }
                pieces.add(piece)
                start = end
            }
            output.addAll(pieces.take(limit - output.size))
        }
        return output.toIntArray()
    }

    fun embed(segments: List<IntArray>): List<FloatArray> {
        val width = segments.maxOf { it.size } + 2
        val tokenIds = LongArray(segments.size * width)
        val attention = LongArray(tokenIds.size)
        for ((i, tokens) in segments.withIndex()) {
            val offset = i * width
            tokenIds[offset] = cls.toLong()
            tokens.forEachIndexed { j, token -> tokenIds[offset + j + 1] = token.toLong() }
            tokenIds[offset + tokens.size + 1] = sep.toLong()
            attention.fill(1, offset, offset + tokens.size + 2)
        }
        val shape = longArrayOf(segments.size.toLong(), width.toLong())
        OnnxTensor.createTensor(environment, LongBuffer.wrap(tokenIds), shape).use { ids ->
            OnnxTensor.createTensor(environment, LongBuffer.wrap(attention), shape).use { mask ->
                OnnxTensor.createTensor(environment, LongBuffer.wrap(LongArray(tokenIds.size)), shape).use { types ->
                    val inputs = mutableMapOf("input_ids" to ids, "attention_mask" to mask)
                    if ("token_type_ids" in session.inputNames) inputs["token_type_ids"] = types
                    session.run(inputs).use { output ->
                        val tensor = output.get("last_hidden_state").orElse(null) as? OnnxTensor
                            ?: throw IOException("Missing BGE hidden state")
                        val buffer = tensor.floatBuffer
                        return segments.indices.map { index ->
                            buffer.position(index * width * 512)
                            val vector = FloatArray(512).also { buffer.get(it) }
                            val norm = sqrt(vector.sumOf { (it * it).toDouble() }).toFloat()
                            if (norm > 0 && norm.isFinite()) for (i in vector.indices) vector[i] /= norm
                            vector
                        }
                    }
                }
            }
        }
    }
    override fun close() = session.close()

    private fun isCjk(cp: Int) = cp in 0x4e00..0x9fff || cp in 0x3400..0x4dbf ||
        cp in 0x20000..0x2a6df || cp in 0x2a700..0x2b73f || cp in 0x2b740..0x2b81f ||
        cp in 0x2b820..0x2ceaf || cp in 0xf900..0xfaff || cp in 0x2f800..0x2fa1f
    private fun isPunctuation(cp: Int, type: Int) = cp in 33..47 || cp in 58..64 ||
        cp in 91..96 || cp in 123..126 || type in Character.DASH_PUNCTUATION.toInt()..Character.OTHER_PUNCTUATION.toInt() ||
        type == Character.INITIAL_QUOTE_PUNCTUATION.toInt() || type == Character.FINAL_QUOTE_PUNCTUATION.toInt()
}
