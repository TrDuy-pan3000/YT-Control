package com.example.yt_control

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {

    companion object {
        private const val DEVICE_CHANNEL = "yt_control/device"
        private val SMART_TUBE_PACKAGES = listOf(
            "org.smarttube.beta",
            "com.teamsmart.videomanager.tv",
            "com.liskovsoft.smarttubetv",
            "com.google.android.youtube.tv"
        )
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DEVICE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isAndroidTv" -> result.success(isAndroidTv())
                    "getDeviceName" -> result.success(Build.MODEL ?: "Android TV")
                    "startHubService" -> result.success(startHubService())
                    "stopHubService" -> result.success(stopHubService())
                    "launchSmartTube" -> result.success(launchSmartTube())
                    "getSystemVolume" -> result.success(getSystemVolume())
                    "setSystemVolume" -> {
                        val level = call.argument<Number>("level")?.toInt()
                        if (level == null) {
                            result.success(null)
                        } else {
                            result.success(setSystemVolume(level))
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun getSystemVolume(): Int? {
        return try {
            val audioManager =
                applicationContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                    ?: return null
            val max = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
            if (max <= 0) return null
            val current = audioManager.getStreamVolume(AudioManager.STREAM_MUSIC)
            ((current * 100.0) / max).roundToInt().coerceIn(0, 100)
        } catch (_: Exception) {
            null
        }
    }

    private fun setSystemVolume(level: Int): Int? {
        return try {
            val audioManager =
                applicationContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                    ?: return null
            val max = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
            if (max <= 0) return null
            val clamped = level.coerceIn(0, 100)
            val target = ((clamped * max) / 100.0).roundToInt().coerceIn(0, max)
            audioManager.setStreamVolume(
                AudioManager.STREAM_MUSIC,
                target,
                AudioManager.FLAG_SHOW_UI
            )
            ((target * 100.0) / max).roundToInt().coerceIn(0, 100)
        } catch (_: Exception) {
            null
        }
    }

    @Suppress("DEPRECATION")
    private fun isAndroidTv(): Boolean {
        return packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK) ||
            packageManager.hasSystemFeature(PackageManager.FEATURE_TELEVISION)
    }

    private fun startHubService(): Boolean {
        return try {
            val intent = Intent(this, TvHubService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(intent)
            } else {
                startService(intent)
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun stopHubService(): Boolean {
        return try {
            val intent = Intent(this, TvHubService::class.java)
            stopService(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun launchSmartTube(): Boolean {
        for (pkg in SMART_TUBE_PACKAGES) {
            val intent = packageManager.getLeanbackLaunchIntentForPackage(pkg)
                ?: packageManager.getLaunchIntentForPackage(pkg)
            if (intent != null) {
                intent.addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT
                )
                return try {
                    startActivity(intent)
                    true
                } catch (_: Exception) {
                    false
                }
            }
        }
        return false
    }
}

