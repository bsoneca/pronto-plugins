package __APPLICATION_ID__

import android.content.res.AssetManager
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import android.util.Log

// The main looper owns both MediaPlayer and its callbacks. Never let a range
// from JS extend outside its asset: the descriptor is for the entire APK.
class AudioClips(private val assets: AssetManager, private val answer: (Long, String) -> Unit) {
    private val main = Handler(Looper.getMainLooper())
    private val players = mutableMapOf<Long, MediaPlayer>()
    private var active = true

    fun foreground(value: Boolean) {
        active = value
        if (!active) players.keys.toList().forEach { finish(it, "stopped") }
    }

    private fun finish(id: Long, state: String) {
        val player = players.remove(id) ?: return
        player.release()
        Log.d("pronto", "audio $id $state")
        answer(id, state)
    }

    fun request(id: Long, path: String, offset: Long, size: Long) {
        main.post {
            if (path.isEmpty()) return@post finish(id, "stopped")
            if (!active || id in players || players.size >= 8) return@post answer(id, "error")
            try {
                require(path.endsWith(".mp3", true) && ".." !in path.split('/') && !path.startsWith('/'))
                assets.openFd(path).use { fd ->
                    val length = if (size == -1L) fd.length else size
                    require(offset >= 0 && length > 0 && offset <= fd.length - length)
                    val player = MediaPlayer()
                    players[id] = player
                    player.setDataSource(fd.fileDescriptor, fd.startOffset + offset, length)
                    player.setOnPreparedListener {
                        if (players[id] === it) {
                            it.start()
                            Log.d("pronto", "audio $id playing offset=$offset bytes=$length duration=${it.duration}")
                            answer(id, "playing")
                        }
                    }
                    player.setOnCompletionListener { finish(id, "ended") }
                    player.setOnErrorListener { _, _, _ -> finish(id, "error"); true }
                    player.prepareAsync()
                }
            } catch (_: Exception) {
                if (id in players) finish(id, "error") else answer(id, "error")
            }
        }
    }
}
