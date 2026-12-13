package dev.orgbots.orgbots

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

class MainActivity : FlutterActivity() {
    private var speaker: Speaker? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        speaker = Speaker(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun onDestroy() {
        speaker?.shutdown()
        speaker = null
        super.onDestroy()
    }
}

/**
 * Reads a bot's replies aloud in a voice chat, on the `orgbots/speech` channel: `speak`
 * answers once the words have been said (or cut short), `stop` cuts them short, and
 * `voices` lists the phone's voices. The phone's own engine, so nothing leaves it.
 */
class Speaker(context: Context, messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    private val main = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(messenger, "orgbots/speech")

    /** `speak` calls waiting for their words to finish, by utterance id. */
    private val pending = mutableMapOf<String, MethodChannel.Result>()

    /** Calls that came before the engine was ready. */
    private val queued = mutableListOf<() -> Unit>()
    private var ready = false
    private var failed = false

    private val tts: TextToSpeech = TextToSpeech(context) { status ->
        main.post {
            ready = status == TextToSpeech.SUCCESS
            failed = !ready
            queued.forEach { it() }
            queued.clear()
        }
    }

    init {
        tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) {}

            override fun onDone(utteranceId: String?) = finish(utteranceId)

            @Deprecated("Deprecated in Java")
            override fun onError(utteranceId: String?) = finish(utteranceId)

            override fun onError(utteranceId: String?, errorCode: Int) = finish(utteranceId)

            override fun onStop(utteranceId: String?, interrupted: Boolean) = finish(utteranceId)
        })
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (!ready && !failed) {
            queued.add { onMethodCall(call, result) }
            return
        }
        when (call.method) {
            "speak" -> {
                val text = call.argument<String>("text")
                if (!ready || text.isNullOrBlank()) return result.success(null)
                val voice = call.argument<String>("voice")
                // No voice is the phone's default, not whichever was picked last.
                val chosen = if (voice != null) tts.voices?.firstOrNull { it.name == voice } else null
                (chosen ?: tts.defaultVoice)?.let { tts.voice = it }
                // The engine refuses text past its limit, so a long reply is spoken in
                // pieces; the call answers when the last one is done.
                val pieces = pieces(text, TextToSpeech.getMaxSpeechInputLength())
                val id = UUID.randomUUID().toString()
                val last = "$id#${pieces.size - 1}"
                pending[last] = result
                pieces.forEachIndexed { i, piece ->
                    val mode = if (i == 0) TextToSpeech.QUEUE_FLUSH else TextToSpeech.QUEUE_ADD
                    if (tts.speak(piece, mode, null, "$id#$i") != TextToSpeech.SUCCESS) {
                        return finish(last)
                    }
                }
            }
            "stop" -> {
                if (ready) tts.stop()
                finishAll()
                result.success(null)
            }
            "voices" -> result.success(
                if (!ready) emptyList()
                else tts.voices.orEmpty()
                    .filter { !it.isNetworkConnectionRequired }
                    .map { mapOf("id" to it.name, "name" to it.name, "locale" to it.locale.toLanguageTag()) }
            )
            else -> result.notImplemented()
        }
    }

    /** `text` in pieces of at most `max` characters, broken after a sentence or a word. */
    private fun pieces(text: String, max: Int): List<String> {
        val out = mutableListOf<String>()
        var rest = text.trim()
        while (rest.length > max) {
            val head = rest.substring(0, max)
            val cut = listOf(". ", "! ", "? ", "\n").maxOf { head.lastIndexOf(it) }
                .takeIf { it > max / 2 }?.plus(1)
                ?: head.lastIndexOf(' ').takeIf { it > 0 }
                ?: max
            out.add(rest.substring(0, cut).trim())
            rest = rest.substring(cut).trim()
        }
        if (rest.isNotEmpty()) out.add(rest)
        return out
    }

    private fun finish(id: String?) {
        main.post { pending.remove(id ?: return@post)?.success(null) }
    }

    private fun finishAll() {
        main.post {
            val waiting = pending.values.toList()
            pending.clear()
            waiting.forEach { it.success(null) }
        }
    }

    fun shutdown() {
        channel.setMethodCallHandler(null)
        finishAll()
        tts.shutdown()
    }
}
