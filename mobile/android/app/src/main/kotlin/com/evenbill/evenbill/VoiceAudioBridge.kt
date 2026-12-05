package com.evenbill.evenbill

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import kotlin.concurrent.thread

/**
 * Full-duplex 16kHz PCM16 capture (with AEC/NS) + 24kHz PCM16 playback bridge
 * for server-relayed Gemini Live voice sessions.
 */
class VoiceAudioBridge(private val context: Context) {
  private val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
  private val mainHandler = Handler(Looper.getMainLooper())
  private val lock = Any()

  @Volatile private var eventSink: EventChannel.EventSink? = null
  @Volatile private var running = false
  @Volatile private var isMuted = false

  private var audioRecord: AudioRecord? = null
  private var audioTrack: AudioTrack? = null
  private var echoCanceler: AcousticEchoCanceler? = null
  private var noiseSuppressor: NoiseSuppressor? = null
  private var recordThread: Thread? = null
  private var playbackExecutor: ExecutorService? = null

  fun attach(messenger: BinaryMessenger) {
    MethodChannel(messenger, "com.evenbill.evenbill/voice_audio")
      .setMethodCallHandler { call, result ->
        when (call.method) {
          "start" -> {
            val inputRate = (call.argument<Number>("inputSampleRate")?.toInt()) ?: 16000
            val outputRate = (call.argument<Number>("outputSampleRate")?.toInt()) ?: 24000
            val speakerOn = call.argument<Boolean>("speakerOn") ?: true
            try {
              start(inputRate, outputRate, speakerOn)
              result.success(null)
            } catch (sec: SecurityException) {
              result.error("MIC_PERMISSION_DENIED", "Microphone permission is required.", null)
            } catch (ex: Exception) {
              result.error("AUDIO_START_FAILED", ex.message ?: "Unable to start voice audio.", null)
            }
          }
          "writeAudio" -> {
            val bytes = call.argument<ByteArray>("bytes")
            if (bytes != null && bytes.isNotEmpty()) {
              enqueuePlayback(bytes)
            }
            result.success(null)
          }
          "flushOutput" -> {
            flushOutput()
            result.success(null)
          }
          "setMuted" -> {
            isMuted = call.argument<Boolean>("muted") ?: false
            result.success(null)
          }
          "setSpeakerphone" -> {
            val enabled = call.argument<Boolean>("enabled") ?: true
            applySpeakerphone(enabled)
            result.success(null)
          }
          "stop" -> {
            stop()
            result.success(null)
          }
          else -> result.notImplemented()
        }
      }

    EventChannel(messenger, "com.evenbill.evenbill/voice_audio_stream")
      .setStreamHandler(
        object : EventChannel.StreamHandler {
          override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
            eventSink = events
          }

          override fun onCancel(arguments: Any?) {
            eventSink = null
          }
        },
      )
  }

  @SuppressLint("MissingPermission")
  private fun start(inputSampleRate: Int, outputSampleRate: Int, speakerOn: Boolean) {
    if (context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
      throw SecurityException("RECORD_AUDIO permission not granted")
    }

    stop()

    synchronized(lock) {
      isMuted = false
      audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
      applySpeakerphone(speakerOn)

      val chunkBytes = maxOf(640, (inputSampleRate / 25) * 2) // 40ms mono PCM16 frames
      val minRecBuf = AudioRecord.getMinBufferSize(
        inputSampleRate,
        AudioFormat.CHANNEL_IN_MONO,
        AudioFormat.ENCODING_PCM_16BIT,
      )
      val recBufSize = maxOf(minRecBuf, chunkBytes * 4)

      val recorder = AudioRecord(
        MediaRecorder.AudioSource.VOICE_COMMUNICATION,
        inputSampleRate,
        AudioFormat.CHANNEL_IN_MONO,
        AudioFormat.ENCODING_PCM_16BIT,
        recBufSize,
      )
      if (recorder.state != AudioRecord.STATE_INITIALIZED) {
        recorder.release()
        throw IllegalStateException("AudioRecord failed to initialize")
      }

      try {
        if (AcousticEchoCanceler.isAvailable()) {
          echoCanceler = AcousticEchoCanceler.create(recorder.audioSessionId)?.apply {
            enabled = true
          }
        }
        if (NoiseSuppressor.isAvailable()) {
          noiseSuppressor = NoiseSuppressor.create(recorder.audioSessionId)?.apply {
            enabled = true
          }
        }
      } catch (_: Throwable) {}

      val minTrackBuf = AudioTrack.getMinBufferSize(
        outputSampleRate,
        AudioFormat.CHANNEL_OUT_MONO,
        AudioFormat.ENCODING_PCM_16BIT,
      )
      val trackBufSize = maxOf(minTrackBuf, (outputSampleRate / 5) * 2)
      val track = AudioTrack.Builder()
        .setAudioAttributes(
          AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
            .build(),
        )
        .setAudioFormat(
          AudioFormat.Builder()
            .setSampleRate(outputSampleRate)
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
            .build(),
        )
        .setTransferMode(AudioTrack.MODE_STREAM)
        .setBufferSizeInBytes(trackBufSize)
        .build()

      if (track.state != AudioTrack.STATE_INITIALIZED) {
        track.release()
        recorder.release()
        throw IllegalStateException("AudioTrack failed to initialize")
      }

      track.play()
      recorder.startRecording()

      audioRecord = recorder
      audioTrack = track
      playbackExecutor = Executors.newSingleThreadExecutor()
      running = true

      recordThread = thread(start = true, isDaemon = true, name = "EvenBillVoiceMic") {
        val buffer = ByteArray(chunkBytes)
        while (running) {
          val read = try {
            recorder.read(buffer, 0, buffer.size)
          } catch (_: Throwable) {
            -1
          }
          if (read > 0 && running && !isMuted) {
            val copy = buffer.copyOf(read)
            mainHandler.post {
              if (running) {
                eventSink?.success(copy)
              }
            }
          }
        }
      }
    }
  }

  private fun enqueuePlayback(bytes: ByteArray) {
    val exec = playbackExecutor ?: return
    val track = audioTrack ?: return
    if (!running || exec.isShutdown) return
    exec.execute {
      if (!running) return@execute
      try {
        track.write(bytes, 0, bytes.size)
      } catch (_: Throwable) {}
    }
  }

  private fun flushOutput() {
    val exec = playbackExecutor ?: return
    val track = audioTrack ?: return
    if (exec.isShutdown) return
    exec.execute {
      try {
        track.pause()
        track.flush()
        track.play()
      } catch (_: Throwable) {}
    }
  }

  private fun applySpeakerphone(enabled: Boolean) {
    try {
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        val targetType = if (enabled) {
          AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
        } else {
          AudioDeviceInfo.TYPE_BUILTIN_EARPIECE
        }
        val device = audioManager.availableCommunicationDevices.firstOrNull { it.type == targetType }
        if (device != null) {
          audioManager.setCommunicationDevice(device)
        }
      } else {
        @Suppress("DEPRECATION")
        audioManager.isSpeakerphoneOn = enabled
      }
    } catch (_: Throwable) {}
  }

  fun stop() {
    synchronized(lock) {
      running = false
      isMuted = false

      try {
        recordThread?.join(250)
      } catch (_: Throwable) {}
      recordThread = null

      try {
        echoCanceler?.release()
      } catch (_: Throwable) {}
      echoCanceler = null

      try {
        noiseSuppressor?.release()
      } catch (_: Throwable) {}
      noiseSuppressor = null

      try {
        audioRecord?.stop()
      } catch (_: Throwable) {}
      try {
        audioRecord?.release()
      } catch (_: Throwable) {}
      audioRecord = null

      try {
        playbackExecutor?.shutdownNow()
      } catch (_: Throwable) {}
      playbackExecutor = null

      try {
        audioTrack?.pause()
        audioTrack?.flush()
        audioTrack?.stop()
      } catch (_: Throwable) {}
      try {
        audioTrack?.release()
      } catch (_: Throwable) {}
      audioTrack = null

      try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
          audioManager.clearCommunicationDevice()
        } else {
          @Suppress("DEPRECATION")
          audioManager.isSpeakerphoneOn = false
        }
        audioManager.mode = AudioManager.MODE_NORMAL
      } catch (_: Throwable) {}
    }
  }
}
