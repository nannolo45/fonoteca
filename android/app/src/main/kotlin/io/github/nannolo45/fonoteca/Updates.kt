package io.github.nannolo45.fonoteca

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

/** Hands a downloaded APK to Android as an update of this app. */
object Updates {
    private var channel: MethodChannel? = null
    private val main = Handler(Looper.getMainLooper())

    fun attach(messenger: BinaryMessenger, context: Context) {
        channel = MethodChannel(messenger, "fonoteca/update").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "allowed" -> result.success(Build.VERSION.SDK_INT < 26 || context.packageManager.canRequestPackageInstalls())
                    "openPermission" -> {
                        if (Build.VERSION.SDK_INT >= 26) {
                            context.startActivity(
                                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}"))
                                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                            )
                        }
                        result.success(null)
                    }
                    "install" -> {
                        val apk = File(call.argument<String>("path")!!)
                        thread {
                            try {
                                install(context, apk)
                                main.post { result.success(null) }
                            } catch (e: Exception) {
                                main.post { result.error("failed", e.message, null) }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun install(context: Context, apk: File) {
        val installer = context.packageManager.packageInstaller
        // Leftovers of attempts that were broken off.
        installer.mySessions.forEach { runCatching { installer.abandonSession(it.sessionId) } }
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(context.packageName)
        params.setSize(apk.length())
        val id = installer.createSession(params)
        installer.openSession(id).use { session ->
            session.openWrite("base.apk", 0, apk.length()).use { out ->
                apk.inputStream().use { it.copyTo(out, 64 * 1024) }
                session.fsync(out)
            }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
            session.commit(PendingIntent.getBroadcast(context, id, Intent(context, UpdateReceiver::class.java), flags).intentSender)
        }
    }

    /** Null means that the person said no. */
    internal fun tell(message: String?) {
        main.post { channel?.invokeMethod("status", message) }
    }
}

/** Hears from Android how an installation goes. */
class UpdateReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT) ?: return
                try {
                    context.startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                } catch (e: Exception) {
                    Updates.tell(e.message ?: "")
                }
            }
            PackageInstaller.STATUS_SUCCESS -> Unit
            PackageInstaller.STATUS_FAILURE_ABORTED -> Updates.tell(null)
            else -> Updates.tell(intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: "Error $status")
        }
    }
}

/** An update closes the app without a word, so leave a way back in. */
class UpdatedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        File(context.cacheDir, "updates").deleteRecursively()
        val open = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel("updates", "Updates", NotificationManager.IMPORTANCE_DEFAULT))
            android.app.Notification.Builder(context, "updates")
        } else {
            @Suppress("DEPRECATION") android.app.Notification.Builder(context)
        }
        manager.notify(
            2000,
            builder.setSmallIcon(R.drawable.ic_notification)
                .setContentTitle("Fonoteca is updated")
                .setContentText("Tap to open it")
                .setAutoCancel(true)
                .setContentIntent(PendingIntent.getActivity(context, 0, open, PendingIntent.FLAG_IMMUTABLE))
                .build(),
        )
    }
}
