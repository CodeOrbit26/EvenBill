package com.evenbill.evenbill

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
  private var voiceAudioBridge: VoiceAudioBridge? = null

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    val bridge = VoiceAudioBridge(applicationContext)
    bridge.attach(flutterEngine.dartExecutor.binaryMessenger)
    voiceAudioBridge = bridge

    MethodChannel(
      flutterEngine.dartExecutor.binaryMessenger,
      "com.evenbill.evenbill/app_config",
    ).setMethodCallHandler { call, result ->
      when (call.method) {
        "getDefaultWebClientId" -> {
          val resId = resources.getIdentifier(
            "default_web_client_id",
            "string",
            packageName,
          )
          val value = if (resId != 0) getString(resId).trim() else ""
          result.success(value.ifEmpty { null })
        }
        else -> result.notImplemented()
      }
    }
  }

  override fun onDestroy() {
    voiceAudioBridge?.stop()
    voiceAudioBridge = null
    super.onDestroy()
  }
}
