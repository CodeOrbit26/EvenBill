import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/di/injection.dart';
import '../../core/models/entitlement_model.dart';
import '../../core/models/expense_model.dart';
import '../../core/services/qr_scanner_controller.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/utils/upi_qr_parser.dart';
import '../subscription/pro_paywall_screen.dart';
import 'upi_payment_confirmation_screen.dart';

enum _ScannerScreenState {
  initializing,
  ready,
  permissionDenied,
  permissionPermanentlyDenied,
  cameraError,
}

/// Camera-first UPI QR scanner screen.
///
/// Opens the device camera immediately on mount and shows only the camera
/// viewfinder, four-corner scan frame, alignment hint, back navigation, torch
/// toggle, and real permission/error recovery states.
class ScanAndPayScreen extends StatefulWidget {
  final VoidCallback onBack;
  final String defaultCurrency;
  final Function(ExpenseModel)? onPaymentRecorded;
  final QrScannerSessionFactory? scannerSessionFactory;
  final ExternalUpiLauncher? upiLauncher;
  final EntitlementModel? entitlement;

  const ScanAndPayScreen({
    super.key,
    required this.onBack,
    this.defaultCurrency = 'INR',
    this.onPaymentRecorded,
    this.scannerSessionFactory,
    this.upiLauncher,
    this.entitlement,
  });

  @override
  State<ScanAndPayScreen> createState() => _ScanAndPayScreenState();
}

class _ScanAndPayScreenState extends State<ScanAndPayScreen>
    with WidgetsBindingObserver {
  QrScannerSession? _session;
  StreamSubscription<String>? _payloadSub;
  EntitlementModel? _entitlement;
  bool _checkingAccess = false;

  _ScannerScreenState _screenState = _ScannerScreenState.initializing;
  String? _cameraErrorMessage;
  String? _invalidQrMessage;
  Future<void>? _activeInitFuture;
  bool _isStartingCamera = false;
  bool _isScanLocked = false;
  bool _isConfirmationOpen = false;
  bool _isDisposed = false;
  bool _cameraStarted = false;

  bool get _hasScanAccess =>
      (_entitlement?.isPro ?? false) &&
      (_entitlement?.scanAndPayEnabled ?? false);

  QrScannerSession _ensureSession() {
    final existing = _session;
    if (existing != null) return existing;
    final created =
        widget.scannerSessionFactory?.call() ?? MobileQrScannerSession();
    _session = created;
    _payloadSub = created.qrPayloads.listen(_onBarcodeDetected);
    return created;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _entitlement = widget.entitlement ?? Injection.dataCache.cachedEntitlement;
    Injection.dataCache.entitlementNotifier.addListener(_onEntitlementChanged);
    if (_hasScanAccess) {
      _ensureSession();
      unawaited(_initializeCamera(requestPermission: true));
      if (widget.entitlement == null) {
        unawaited(_verifyEntitlementInBackground());
      }
    } else if (widget.entitlement != null) {
      _checkingAccess = false;
    } else {
      _checkingAccess = true;
      unawaited(_verifyEntitlementInBackground());
    }
  }

  void _onEntitlementChanged() {
    if (_isDisposed || !mounted || widget.entitlement != null) return;
    final next = Injection.dataCache.cachedEntitlement;
    if (next == _entitlement) return;
    setState(() {
      _entitlement = next;
      _checkingAccess = false;
    });
    if (_hasScanAccess) {
      _ensureSession();
      if (!_cameraStarted) {
        unawaited(_initializeCamera(requestPermission: true));
      }
    } else {
      unawaited(_pauseCameraForLifecycle());
    }
  }

  Future<void> _verifyEntitlementInBackground() async {
    try {
      final fetched = await Injection.dataCache.deduplicate<EntitlementModel>(
        'profile:entitlements',
        () => Injection.subscriptionRepository.getEntitlements().timeout(
          const Duration(seconds: 12),
        ),
      );
      Injection.dataCache.setEntitlement(fetched);
      if (_isDisposed || !mounted) return;
      final hadAccess = _hasScanAccess;
      setState(() {
        _entitlement = fetched;
        _checkingAccess = false;
      });
      if (!hadAccess && _hasScanAccess) {
        _ensureSession();
        unawaited(_initializeCamera(requestPermission: true));
      } else if (hadAccess && !_hasScanAccess) {
        unawaited(_pauseCameraForLifecycle());
      }
    } catch (_) {
      if (_isDisposed || !mounted) return;
      setState(() => _checkingAccess = false);
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    WidgetsBinding.instance.removeObserver(this);
    Injection.dataCache.entitlementNotifier.removeListener(
      _onEntitlementChanged,
    );
    unawaited(_payloadSub?.cancel());
    final session = _session;
    if (session != null) {
      unawaited(session.dispose());
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_isDisposed) return;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      unawaited(_pauseCameraForLifecycle());
    } else if (state == AppLifecycleState.resumed) {
      if (_hasScanAccess && !_isConfirmationOpen && _invalidQrMessage == null) {
        unawaited(_initializeCamera(requestPermission: false));
      }
    }
  }

  Future<void> _pauseCameraForLifecycle() async {
    if (_cameraStarted) {
      _cameraStarted = false;
      try {
        await _session?.pause();
      } catch (_) {}
    }
  }

  Future<void> _initializeCamera({required bool requestPermission}) {
    final existing = _activeInitFuture;
    if (existing != null) {
      return existing;
    }
    final future =
        _performInitializeCamera(requestPermission: requestPermission)
            .whenComplete(() {
              _activeInitFuture = null;
            });
    _activeInitFuture = future;
    return future;
  }

  Future<void> _performInitializeCamera({
    required bool requestPermission,
  }) async {
    if (_isDisposed || _cameraStarted || !_hasScanAccess) return;
    final session = _ensureSession();
    final wasAlreadyReady = _screenState == _ScannerScreenState.ready;
    if (mounted) {
      setState(() {
        if (!wasAlreadyReady) {
          _screenState = _ScannerScreenState.initializing;
        } else {
          _isStartingCamera = true;
        }
        _cameraErrorMessage = null;
      });
    }

    try {
      var perm = await session.checkPermission();
      if (perm == QrCameraPermissionStatus.denied && requestPermission) {
        perm = await session.requestPermission();
      }
      if (_isDisposed || !mounted) return;

      if (perm == QrCameraPermissionStatus.denied) {
        setState(() => _screenState = _ScannerScreenState.permissionDenied);
        return;
      }
      if (perm == QrCameraPermissionStatus.permanentlyDenied) {
        setState(
          () => _screenState = _ScannerScreenState.permissionPermanentlyDenied,
        );
        return;
      }

      // Ensure MobileScanner is mounted in the widget tree before calling
      // MobileScannerController.start(), avoiding controllerNotAttached errors.
      final needsMount = _screenState != _ScannerScreenState.ready;
      setState(() {
        _screenState = _ScannerScreenState.ready;
        _isStartingCamera = true;
        _cameraErrorMessage = null;
      });
      if (needsMount) {
        final frameAttached = Completer<void>();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!frameAttached.isCompleted) frameAttached.complete();
        });
        WidgetsBinding.instance.ensureVisualUpdate();
        await frameAttached.future;
        if (_isDisposed || !mounted) return;
      }

      await session.start();
      if (_isDisposed || !mounted) return;
      _cameraStarted = true;
      setState(() {
        _isStartingCamera = false;
        _cameraErrorMessage = null;
      });
    } catch (e) {
      debugPrint('[ScanAndPay] Camera start failed: $e');
      if (_isDisposed || !mounted) return;
      _cameraStarted = false;
      setState(() {
        _isStartingCamera = false;
        _screenState = _ScannerScreenState.cameraError;
        _cameraErrorMessage = 'Unable to start the device camera. Please check camera availability and try again.';
      });
    }
  }

  Future<void> _onBarcodeDetected(String rawPayload) async {
    if (_isDisposed ||
        !mounted ||
        !_hasScanAccess ||
        _isScanLocked ||
        _isConfirmationOpen) {
      return;
    }
    // Lock immediately before awaiting pause so duplicate camera frames are ignored.
    _isScanLocked = true;
    _cameraStarted = false;
    try {
      await _session?.pause();
    } catch (_) {}

    if (_isDisposed || !mounted) return;

    final parsed = UpiQrParser.parse(rawPayload);
    if (parsed is! UpiQrParseSuccess) {
      final failure = parsed as UpiQrParseFailure;
      setState(() {
        _invalidQrMessage = failure.message;
      });
      return;
    }

    _isConfirmationOpen = true;
    final completed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => UpiPaymentConfirmationScreen(
          payload: parsed.payload,
          defaultCurrency: widget.defaultCurrency,
          upiLauncher: widget.upiLauncher,
          onPaymentRecorded: (expense) {
            Navigator.of(context).pop(true);
            widget.onPaymentRecorded?.call(expense);
          },
        ),
      ),
    );
    _isConfirmationOpen = false;
    if (_isDisposed || !mounted) return;
    if (completed == true) {
      widget.onBack();
      return;
    }

    // Returned via back button: unlock scanner and resume camera cleanly.
    await _rescan();
  }

  Future<void> _rescan() async {
    if (_isDisposed || !mounted) return;
    setState(() {
      _invalidQrMessage = null;
      _isScanLocked = false;
    });
    await _initializeCamera(requestPermission: false);
  }

  Future<void> _handleOpenSettings() async {
    await _session?.openDeviceSettings();
  }

  @override
  Widget build(BuildContext context) {
    if (_checkingAccess) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Stack(
            children: [
              Positioned(
                top: 8,
                left: 8,
                child: IconButton(
                  tooltip: 'Back',
                  icon: const Icon(
                    Icons.arrow_back_rounded,
                    color: Colors.white,
                  ),
                  onPressed: widget.onBack,
                ),
              ),
              const Center(
                child: CircularProgressIndicator(color: Colors.white),
              ),
            ],
          ),
        ),
      );
    }

    if (!_hasScanAccess) {
      return ProPaywallScreen(
        onBack: widget.onBack,
        onUpgradeSuccess: () {
          final updated = Injection.dataCache.cachedEntitlement;
          if (!mounted) return;
          setState(() {
            _entitlement = updated;
            _checkingAccess = false;
          });
          if (_hasScanAccess) {
            _ensureSession();
            unawaited(_initializeCamera(requestPermission: true));
          } else {
            unawaited(_verifyEntitlementInBackground());
          }
        },
      );
    }

    final session = _ensureSession();
    final size = MediaQuery.sizeOf(context);
    final frameSide = (size.shortestSide * 0.66).clamp(200.0, 290.0);
    final scanRect = Rect.fromCenter(
      center: Offset(size.width / 2, size.height * 0.45),
      width: frameSide,
      height: frameSide,
    );

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (_screenState == _ScannerScreenState.ready)
            session.buildPreview(
              context: context,
              scanWindow: scanRect,
              errorBuilder: (ctx, msg) => _buildStatePanel(
                icon: Icons.videocam_off_rounded,
                title: 'Camera Unavailable',
                message: msg,
                actionLabel: 'Retry Camera',
                onAction: () => _initializeCamera(requestPermission: false),
              ),
            ),

          if (_screenState == _ScannerScreenState.ready)
            Positioned.fill(
              child: CustomPaint(
                painter: _QrFrameOverlayPainter(scanRect: scanRect),
              ),
            ),

          if (_screenState == _ScannerScreenState.ready &&
              _invalidQrMessage == null)
            Positioned(
              top: scanRect.bottom + 24,
              left: AppSpacing.lg,
              right: AppSpacing.lg,
              child: const Text(
                'Align a UPI QR code within the frame',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),

          if (_screenState == _ScannerScreenState.initializing ||
              _isStartingCamera)
            const Center(
              child: CircularProgressIndicator(color: AppColors.mintAccent),
            ),

          if (_screenState == _ScannerScreenState.permissionDenied)
            _buildStatePanel(
              icon: Icons.camera_alt_outlined,
              title: 'Camera Permission Needed',
              message: 'Allow camera access so EvenBill can scan UPI payment QR codes.',
              actionLabel: 'Allow Camera',
              onAction: () => _initializeCamera(requestPermission: true),
            ),

          if (_screenState == _ScannerScreenState.permissionPermanentlyDenied)
            _buildStatePanel(
              icon: Icons.no_photography_outlined,
              title: 'Camera Access Disabled',
              message: 'Camera permission is disabled in system settings. Enable camera access to scan UPI QR codes.',
              actionLabel: 'Open System Settings',
              onAction: _handleOpenSettings,
            ),

          if (_screenState == _ScannerScreenState.cameraError)
            _buildStatePanel(
              icon: Icons.error_outline_rounded,
              title: 'Unable to Open Camera',
              message:
                  _cameraErrorMessage ??
                  'Camera initialization failed on this device.',
              actionLabel: 'Retry',
              onAction: () => _initializeCamera(requestPermission: false),
            ),

          if (_invalidQrMessage != null)
            Positioned(
              left: AppSpacing.md,
              right: AppSpacing.md,
              bottom: AppSpacing.xl,
              child: SafeArea(
                top: false,
                child: Material(
                  color: const Color(0xFF181B20),
                  borderRadius: BorderRadius.circular(18),
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            const Icon(
                              Icons.qr_code_scanner_rounded,
                              color: Color(0xFFF59E0B),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                _invalidQrMessage!,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            key: const Key('qr_rescan_button'),
                            onPressed: _rescan,
                            style: FilledButton.styleFrom(
                              backgroundColor: AppColors.evergreen,
                              foregroundColor: Colors.white,
                            ),
                            child: const Text('Scan Again'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

          // Minimal top bar: Back, Scan & Pay title, optional flashlight toggle
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                child: Row(
                  children: [
                    IconButton(
                      key: const Key('scanner_back_button'),
                      icon: const Icon(
                        Icons.arrow_back_rounded,
                        color: Colors.white,
                      ),
                      tooltip: 'Back',
                      onPressed: widget.onBack,
                    ),
                    const Expanded(
                      child: Text(
                        'Scan & Pay',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    ValueListenableBuilder<bool>(
                      valueListenable: session.torchAvailable,
                      builder: (context, available, _) {
                        if (_screenState != _ScannerScreenState.ready ||
                            !available) {
                          return const SizedBox(width: 48);
                        }
                        return ValueListenableBuilder<bool>(
                          valueListenable: session.torchEnabled,
                          builder: (context, isOn, _) => IconButton(
                            key: const Key('scanner_torch_button'),
                            tooltip: 'Toggle Flashlight',
                            icon: Icon(
                              isOn
                                  ? Icons.flash_on_rounded
                                  : Icons.flash_off_rounded,
                              color: isOn ? AppColors.mintAccent : Colors.white,
                            ),
                            onPressed: () {
                              unawaited(session.toggleTorch());
                            },
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatePanel({
    required IconData icon,
    required String title,
    required String message,
    required String actionLabel,
    required VoidCallback onAction,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 68,
              height: 68,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 32, color: AppColors.mintAccent),
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.8),
                fontSize: 14,
                height: 1.4,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            FilledButton(
              onPressed: onAction,
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.evergreen,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 14,
                ),
              ),
              child: Text(actionLabel),
            ),
          ],
        ),
      ),
    );
  }
}

class _QrFrameOverlayPainter extends CustomPainter {
  final Rect scanRect;

  _QrFrameOverlayPainter({required this.scanRect});

  @override
  void paint(Canvas canvas, Size size) {
    final fullPath = Path()
      ..addRect(Rect.fromLTWH(0, 0, size.width, size.height));
    final cutoutPath = Path()
      ..addRRect(RRect.fromRectAndRadius(scanRect, const Radius.circular(18)));
    final scrimPath = Path.combine(
      PathOperation.difference,
      fullPath,
      cutoutPath,
    );

    canvas.drawPath(
      scrimPath,
      Paint()..color = Colors.black.withValues(alpha: 0.56),
    );

    // Draw crisp four-corner indicators
    final cornerPaint = Paint()
      ..color = AppColors.mintAccent
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    const arm = 26.0;
    const r = 14.0;

    // Top-left
    canvas.drawPath(
      Path()
        ..moveTo(scanRect.left, scanRect.top + arm)
        ..lineTo(scanRect.left, scanRect.top + r)
        ..quadraticBezierTo(
          scanRect.left,
          scanRect.top,
          scanRect.left + r,
          scanRect.top,
        )
        ..lineTo(scanRect.left + arm, scanRect.top),
      cornerPaint,
    );

    // Top-right
    canvas.drawPath(
      Path()
        ..moveTo(scanRect.right - arm, scanRect.top)
        ..lineTo(scanRect.right - r, scanRect.top)
        ..quadraticBezierTo(
          scanRect.right,
          scanRect.top,
          scanRect.right,
          scanRect.top + r,
        )
        ..lineTo(scanRect.right, scanRect.top + arm),
      cornerPaint,
    );

    // Bottom-left
    canvas.drawPath(
      Path()
        ..moveTo(scanRect.left, scanRect.bottom - arm)
        ..lineTo(scanRect.left, scanRect.bottom - r)
        ..quadraticBezierTo(
          scanRect.left,
          scanRect.bottom,
          scanRect.left + r,
          scanRect.bottom,
        )
        ..lineTo(scanRect.left + arm, scanRect.bottom),
      cornerPaint,
    );

    // Bottom-right
    canvas.drawPath(
      Path()
        ..moveTo(scanRect.right - arm, scanRect.bottom)
        ..lineTo(scanRect.right - r, scanRect.bottom)
        ..quadraticBezierTo(
          scanRect.right,
          scanRect.bottom,
          scanRect.right,
          scanRect.bottom - r,
        )
        ..lineTo(scanRect.right, scanRect.bottom - arm),
      cornerPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _QrFrameOverlayPainter oldDelegate) {
    return oldDelegate.scanRect != scanRect;
  }
}
