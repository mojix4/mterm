package com.mojix.mterm

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Channel "mterm/background":
 *  - start(count, text) / stop(): the foreground service that keeps SSH
 *    sessions and port forwards alive while the app is in the background.
 *  - volumeKeys(bool): while true (a terminal is on screen and the user mapped
 *    the volume keys), Volume Up/Down are sent to Dart as "volume"("up"|"down")
 *    instead of changing the volume.
 *  - Dart receives "disconnectAll" when the notification's Disconnect is tapped.
 */
class MainActivity : FlutterFragmentActivity() {
    private var channel: MethodChannel? = null
    private var volumeKeys = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "mterm/background")
        channel = ch
        SessionService.onDisconnectAll = { runOnUiThread { ch.invokeMethod("disconnectAll", null) } }
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val count = call.argument<Int>("count") ?: 1
                    val text = call.argument<String>("text") ?: ""
                    if (SessionService.running) {
                        // already in the foreground: only the text changes
                        SessionService.update(this, count, text)
                        result.success(true)
                        return@setMethodCallHandler
                    }
                    askNotificationPermission()
                    val i = Intent(this, SessionService::class.java)
                        .putExtra("count", count)
                        .putExtra("text", text)
                    try {
                        if (Build.VERSION.SDK_INT >= 26) startForegroundService(i) else startService(i)
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                "stop" -> {
                    stopService(Intent(this, SessionService::class.java))
                    result.success(true)
                }
                "volumeKeys" -> {
                    volumeKeys = call.arguments as? Boolean ?: false
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun askNotificationPermission() {
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 7)
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (volumeKeys && (event.keyCode == KeyEvent.KEYCODE_VOLUME_UP || event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)) {
            if (event.action == KeyEvent.ACTION_DOWN) {
                channel?.invokeMethod("volume", if (event.keyCode == KeyEvent.KEYCODE_VOLUME_UP) "up" else "down")
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onDestroy() {
        SessionService.onDisconnectAll = null
        // The Flutter engine (and every SSH socket) dies with this activity,
        // so a leftover "sessions active" notification would be a lie.
        if (!isChangingConfigurations) stopService(Intent(this, SessionService::class.java))
        super.onDestroy()
    }
}
