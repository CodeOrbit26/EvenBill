import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';

enum QrCameraPermissionStatus { granted, denied, permanentlyDenied }

/// Camera & QR scanning abstraction backed by `mobile_scanner` in production
/// and cleanly mockable in automated widget tests without introducing fake UI.
abstract class QrScannerSession {
  Stream<String> get qrPayloads;
  ValueListenable<bool> get torchEnabled;
  ValueListenable<bool> get torchAvailable;

  Future<QrCameraPermissionStatus> checkPermission();
  Future<QrCameraPermissionStatus> requestPermission();
  Future<bool> openDeviceSettings();

  Future<void> start();
  Future<void> stop();
  Future<void> pause();
  Future<void> toggleTorch();

  Widget buildPreview({
    required BuildContext context,
    Rect? scanWindow,
    Widget Function(BuildContext, String message)? errorBuilder,
  });

  Future<void> dispose();
}

typedef QrScannerSessionFactory = QrScannerSession Function();

class MobileQrScannerSession implements QrScannerSession {
  MobileQrScannerSession()
    : _controller = MobileScannerController(
        autoStart: false,
        facing: CameraFacing.back,
        detectionSpeed: DetectionSpeed.normal,
        formats: const [BarcodeFormat.qrCode],
      ) {
    _controller.addListener(_syncTorchState);
    _barcodeSub = _controller.barcodes.listen(_handleBarcodeCapture);
  }

  final MobileScannerController _controller;
  final StreamController<String> _payloadController =
      StreamController<String>.broadcast();
  final ValueNotifier<bool> _torchEnabled = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _torchAvailable = ValueNotifier<bool>(true);

  StreamSubscription<BarcodeCapture>? _barcodeSub;
  bool _disposed = false;

  void _syncTorchState() {
    if (_disposed) return;
    final state = _controller.value.torchState;
    _torchAvailable.value = state != TorchState.unavailable;
    _torchEnabled.value = state == TorchState.on || state == TorchState.auto;
  }

  void _handleBarcodeCapture(BarcodeCapture capture) {
    if (_disposed) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw != null && raw.trim().isNotEmpty) {
        _payloadController.add(raw);
        return;
      }
    }
  }

  @override
  Stream<String> get qrPayloads => _payloadController.stream;

  @override
  ValueListenable<bool> get torchEnabled => _torchEnabled;

  @override
  ValueListenable<bool> get torchAvailable => _torchAvailable;

  QrCameraPermissionStatus _mapPermissionStatus(PermissionStatus status) {
    if (status.isGranted || status.isLimited) {
      return QrCameraPermissionStatus.granted;
    }
    if (status.isPermanentlyDenied || status.isRestricted) {
      return QrCameraPermissionStatus.permanentlyDenied;
    }
    return QrCameraPermissionStatus.denied;
  }

  @override
  Future<QrCameraPermissionStatus> checkPermission() async {
    if (kIsWeb) return QrCameraPermissionStatus.granted;
    if (!(Platform.isAndroid || Platform.isIOS)) {
      return QrCameraPermissionStatus.granted;
    }
    final status = await Permission.camera.status;
    return _mapPermissionStatus(status);
  }

  @override
  Future<QrCameraPermissionStatus> requestPermission() async {
    if (kIsWeb) return QrCameraPermissionStatus.granted;
    if (!(Platform.isAndroid || Platform.isIOS)) {
      return QrCameraPermissionStatus.granted;
    }
    final status = await Permission.camera.request();
    return _mapPermissionStatus(status);
  }

  @override
  Future<bool> openDeviceSettings() async {
    try {
      return await openAppSettings();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> start() async {
    if (_disposed) return;
    await _controller.start();
    _syncTorchState();
  }

  @override
  Future<void> stop() async {
    if (_disposed) return;
    await _controller.stop();
    _syncTorchState();
  }

  @override
  Future<void> pause() async {
    if (_disposed) return;
    await _controller.pause();
    _syncTorchState();
  }

  @override
  Future<void> toggleTorch() async {
    if (_disposed || !_torchAvailable.value) return;
    await _controller.toggleTorch();
    _syncTorchState();
  }

  @override
  Widget buildPreview({
    required BuildContext context,
    Rect? scanWindow,
    Widget Function(BuildContext, String message)? errorBuilder,
  }) {
    return MobileScanner(
      controller: _controller,
      scanWindow: scanWindow,
      useAppLifecycleState: false,
      fit: BoxFit.cover,
      errorBuilder: (ctx, error) {
        final msg = error.errorDetails?.message?.isNotEmpty == true
            ? error.errorDetails!.message!
            : 'Camera could not be initialized on this device.';
        if (errorBuilder != null) {
          return errorBuilder(ctx, msg);
        }
        return Center(
          child: Text(
            msg,
            style: const TextStyle(color: Colors.white),
            textAlign: TextAlign.center,
          ),
        );
      },
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _barcodeSub?.cancel();
    _controller.removeListener(_syncTorchState);
    if (_controller.value.isRunning) {
      try {
        await _controller.stop();
      } catch (_) {}
    }
    try {
      await _controller.dispose();
    } catch (_) {}
    _torchEnabled.dispose();
    _torchAvailable.dispose();
    await _payloadController.close();
  }
}
