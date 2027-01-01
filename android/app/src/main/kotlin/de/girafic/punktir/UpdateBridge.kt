package de.girafic.punktir

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Counterpart of lib/platform/android_updater.dart: asks the system to install a new version that the
 * app has loaded and checked. The system asks the person, also whether this app may do that at all.
 */
class UpdateBridge(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private companion object {
        /** They bring their own updates, and their files have another signature. */
        val stores = setOf(
            "com.android.vending",
            "com.amazon.venezia",
            "com.sec.android.app.samsungapps",
            "org.fdroid.fdroid",
        )
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isAble" -> result.success(installer() !in stores)
            "install" -> try {
                install(File(call.arguments as String))
                result.success(null)
            } catch (error: ActivityNotFoundException) {
                result.error("failed", error.message, null)
            }
            else -> result.notImplemented()
        }
    }

    /** Who has installed this app, if that is known. */
    private fun installer(): String? {
        val packages = activity.packageManager
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            packages.getInstallSourceInfo(activity.packageName).installingPackageName
        } else {
            @Suppress("DEPRECATION")
            packages.getInstallerPackageName(activity.packageName)
        }
    }

    private fun install(file: File) {
        val uri = Uri.parse("content://${activity.packageName}.updates/${file.name}")
        // In a task of its own, because this app ends in between.
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, UpdateFiles.TYPE)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        activity.startActivity(intent)
    }
}
