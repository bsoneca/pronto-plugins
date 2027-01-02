package __APPLICATION_ID__

import android.content.Context
import com.bumptech.glide.Glide
import com.bumptech.glide.GlideBuilder

private var quiet = false

/**
 * Glide warns of a picture it could not load with the whole address, query and all, which a release's log must not have. Called before
 * Glide's first use, from the main thread; once for a process, as a second init would drop what the first has loaded.
 */
fun quietGlide(context: Context) {
    if (quiet) return
    quiet = true
    Glide.init(context, GlideBuilder().setLogLevel(DeviceLog.ERRORS))
}
