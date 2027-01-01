package com.novavault.novavault_flutter

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.os.PersistableBundle

/**
 * Copies a secret and clears it later. Android freezes an app soon after the user leaves it, so
 * a timer inside the app would stop. A job still runs.
 */
object SecretClip {
    private const val JOB = 9101
    private const val MARK = "mark"

    fun copy(context: Context, text: String, keepForMs: Long) {
        val mark = "NovaVault ${System.nanoTime()}"
        val clip = ClipData.newPlainText(mark, text)
        // Android 13 and later then hide the text in the preview. The name is the same before that.
        clip.description.extras =
            PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
        clipboard(context).setPrimaryClip(clip)
        // The same number replaces the job of an earlier copy.
        val job = JobInfo.Builder(JOB, ComponentName(context, ClearJob::class.java))
            .setMinimumLatency(keepForMs)
            .setOverrideDeadline(keepForMs + 5_000)
            .setExtras(PersistableBundle().apply { putString(MARK, mark) })
            .build()
        (context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler).schedule(job)
    }

    private fun clipboard(context: Context) =
        context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager

    private fun clear(context: Context, mark: String?) {
        val clipboard = clipboard(context)
        // Android tells only the app in front what was copied. When this app is in front and
        // something newer was copied, leave it. Otherwise clear, because the secret may be there.
        val label = clipboard.primaryClipDescription?.label
        if (label != null && label.toString() != mark) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            clipboard.clearPrimaryClip()
        } else {
            clipboard.setPrimaryClip(ClipData.newPlainText("", ""))
        }
    }

    class ClearJob : JobService() {
        override fun onStartJob(params: JobParameters): Boolean {
            clear(this, params.extras.getString(MARK))
            return false
        }

        override fun onStopJob(params: JobParameters) = false
    }
}
