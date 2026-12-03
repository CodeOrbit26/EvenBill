import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';

import 'voice_models.dart';

abstract class VoicePermissionService {
  Future<VoicePermissionResult> checkMicrophonePermission();
  Future<VoicePermissionResult> requestMicrophonePermission();
  Future<bool> openDeviceAppSettings();
}

class DeviceVoicePermissionService implements VoicePermissionService {
  @override
  Future<VoicePermissionResult> checkMicrophonePermission() async {
    if (kIsWeb) {
      return const VoicePermissionResult(isGranted: true);
    }
    final status = await Permission.microphone.status;
    return VoicePermissionResult(
      isGranted: status.isGranted,
      isPermanentlyDenied: status.isPermanentlyDenied,
    );
  }

  @override
  Future<VoicePermissionResult> requestMicrophonePermission() async {
    if (kIsWeb) {
      return const VoicePermissionResult(isGranted: true);
    }
    final current = await Permission.microphone.status;
    if (current.isGranted) {
      return const VoicePermissionResult(isGranted: true);
    }
    if (current.isPermanentlyDenied) {
      return const VoicePermissionResult(
        isGranted: false,
        isPermanentlyDenied: true,
      );
    }
    final requested = await Permission.microphone.request();
    return VoicePermissionResult(
      isGranted: requested.isGranted,
      isPermanentlyDenied: requested.isPermanentlyDenied,
    );
  }

  @override
  Future<bool> openDeviceAppSettings() => openAppSettings();
}
