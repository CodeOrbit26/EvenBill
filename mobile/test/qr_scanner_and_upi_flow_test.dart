import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/network/token_storage.dart';
import 'package:evenbill/core/services/qr_scanner_controller.dart';
import 'package:evenbill/core/theme/app_theme.dart';
import 'package:evenbill/core/utils/upi_qr_parser.dart';
import 'package:evenbill/screens/payments/scan_and_pay_screen.dart';
import 'package:evenbill/screens/payments/upi_payment_confirmation_screen.dart';

import 'mocks/mock_repositories.dart';

class _TestQrScannerSession implements QrScannerSession {
  final StreamController<String> _payloads =
      StreamController<String>.broadcast();
  final ValueNotifier<bool> _torchEnabled = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _torchAvailable = ValueNotifier<bool>(true);

  QrCameraPermissionStatus currentPermission;
  QrCameraPermissionStatus permissionAfterRequest;
  Future<void> Function()? onRequestPermissionHook;
  bool failStart = false;
  int startCount = 0;
  int pauseCount = 0;
  int disposeCount = 0;
  int openSettingsCount = 0;
  int toggleTorchCount = 0;

  _TestQrScannerSession({
    this.currentPermission = QrCameraPermissionStatus.granted,
    QrCameraPermissionStatus? permissionAfterRequest,
  }) : permissionAfterRequest = permissionAfterRequest ?? currentPermission;

  void emitQr(String payload) {
    if (!_payloads.isClosed) {
      _payloads.add(payload);
    }
  }

  @override
  Stream<String> get qrPayloads => _payloads.stream;

  @override
  ValueListenable<bool> get torchEnabled => _torchEnabled;

  @override
  ValueListenable<bool> get torchAvailable => _torchAvailable;

  @override
  Future<QrCameraPermissionStatus> checkPermission() async => currentPermission;

  @override
  Future<QrCameraPermissionStatus> requestPermission() async {
    if (onRequestPermissionHook != null) {
      await onRequestPermissionHook!();
    }
    currentPermission = permissionAfterRequest;
    return permissionAfterRequest;
  }

  @override
  Future<bool> openDeviceSettings() async {
    openSettingsCount++;
    return true;
  }

  @override
  Future<void> start() async {
    if (failStart) {
      throw Exception('Camera hardware busy');
    }
    startCount++;
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> pause() async {
    pauseCount++;
  }

  @override
  Future<void> toggleTorch() async {
    toggleTorchCount++;
    _torchEnabled.value = !_torchEnabled.value;
  }

  @override
  Widget buildPreview({
    required BuildContext context,
    Rect? scanWindow,
    Widget Function(BuildContext, String message)? errorBuilder,
  }) {
    return const ColoredBox(
      key: Key('live_camera_preview_surface'),
      color: Colors.black,
    );
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
    await _payloads.close();
    _torchEnabled.dispose();
    _torchAvailable.dispose();
  }
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  group('UPI QR Parser & Security Validation Tests', () {
    test('parses valid UPI QR with fixed amount and optional parameters', () {
      final result = UpiQrParser.parse(
        'upi://pay?pa=merchant@okaxis&pn=Sharma%20Tea%20Stall&am=850.50&cu=INR&tn=Morning%20Chai&tr=REF99123&mc=5499',
      );
      expect(result, isA<UpiQrParseSuccess>());
      final payload = (result as UpiQrParseSuccess).payload;
      expect(payload.payeeVpa, 'merchant@okaxis');
      expect(payload.payeeName, 'Sharma Tea Stall');
      expect(payload.amount, 850.50);
      expect(payload.currency, 'INR');
      expect(payload.transactionNote, 'Morning Chai');
      expect(payload.transactionRef, 'REF99123');
      expect(payload.merchantCode, '5499');
      expect(payload.hasFixedAmount, isTrue);
      expect(payload.canEditAmount, isFalse);

      final rebuilt = payload.buildPaymentUri(
        confirmedAmount: 999.0, // Fixed amount must NOT be silently changed
      );
      expect(rebuilt.scheme, 'upi');
      expect(rebuilt.host, 'pay');
      expect(rebuilt.queryParameters['am'], '850.50');
      expect(rebuilt.queryParameters['pa'], 'merchant@okaxis');
    });

    test(
      'parses valid UPI QR without amount allowing user entry & minimum amount',
      () {
        final result = UpiQrParser.parse(
          'upi://pay?pa=bistro.pay@okicici&pn=Cafe%20Bistro&mam=50&cu=INR',
        );
        expect(result, isA<UpiQrParseSuccess>());
        final payload = (result as UpiQrParseSuccess).payload;
        expect(payload.amount, isNull);
        expect(payload.minimumAmount, 50.0);
        expect(payload.hasFixedAmount, isFalse);
        expect(payload.canEditAmount, isTrue);

        final rebuilt = payload.buildPaymentUri(
          confirmedAmount: 225.75,
          customNote: 'Coffee & snacks',
        );
        expect(rebuilt.queryParameters['am'], '225.75');
        expect(rebuilt.queryParameters['tn'], 'Coffee & snacks');
      },
    );

    test('rejects invalid, non-UPI, malformed VPA, unsupported currency, and bad amounts gracefully', () {
      const invalidInputs = <String?>[
        null,
        '',
        '   ',
        'https://evenbill.app/pay?pa=test@upi',
        'WIFI:T:WPA;S:EvenBill;;',
        'upi://mandate?pa=merchant@upi&pn=Sub&cu=INR',
        'upi://pay?pn=MissingVpa&am=100&cu=INR',
        'upi://pay?pa=invalid-vpa-no-at&pn=Merchant&cu=INR',
        'upi://pay?pa=bad..dots@okaxis&pn=Merchant&cu=INR',
        'upi://pay?pa=merchant@okaxis&pn=Merchant&am=100&cu=USD',
        'upi://pay?pa=merchant@okaxis&pn=Merchant&am=0&cu=INR',
        'upi://pay?pa=merchant@okaxis&pn=Merchant&am=-42&cu=INR',
        'upi://pay?pa=merchant@okaxis&pn=Merchant&am=abc&cu=INR',
        'upi://pay?pa=merchant@okaxis&pn=Merchant&am=12.345&cu=INR',
      ];

      for (final raw in invalidInputs) {
        final parsed = UpiQrParser.parse(raw);
        expect(
          parsed,
          isA<UpiQrParseFailure>(),
          reason: 'Expected rejection for payload input: $raw',
        );
        expect(
          (parsed as UpiQrParseFailure).message,
          UpiQrParser.unsupportedQrMessage,
        );
      }
    });
  });

  group('Camera-First ScanAndPayScreen & Post-Scan Confirmation Tests', () {
    late InMemoryTokenStorage tokens;
    late MockAuthRepository mockAuth;
    late MockGroupRepository mockGroup;
    late MockExpenseRepository mockExpense;

    setUp(() {
      tokens = InMemoryTokenStorage();
      mockAuth = MockAuthRepository(tokenStorage: tokens);
      mockGroup = MockGroupRepository();
      mockExpense = MockExpenseRepository();
      final mockSub = MockSubscriptionRepository.pro();
      Injection.setMockRepositories(
        tokens: tokens,
        auth: mockAuth,
        group: mockGroup,
        expense: mockExpense,
        subscription: mockSub,
      );
      Injection.dataCache.setEntitlement(mockSub.currentEntitlement);
    });

    tearDown(() {
      Injection.reset();
    });

    void setPhoneViewport(WidgetTester tester) {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
    }

    testWidgets(
      'opens camera immediately with minimal scanner UI and zero fake presets or form inputs',
      (tester) async {
        setPhoneViewport(tester);
        final session = _TestQrScannerSession();

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: ScanAndPayScreen(
              onBack: () {},
              scannerSessionFactory: () => session,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(session.startCount, 1);
        expect(
          find.byKey(const Key('live_camera_preview_surface')),
          findsOneWidget,
        );
        expect(find.text('Scan & Pay'), findsOneWidget);
        expect(
          find.text('Align a UPI QR code within the frame'),
          findsOneWidget,
        );
        expect(find.byTooltip('Toggle Flashlight'), findsOneWidget);
        expect(find.byIcon(Icons.flash_off_rounded), findsOneWidget);

        // Toggle torch
        await tester.tap(find.byKey(const Key('scanner_torch_button')));
        await tester.pumpAndSettle();
        expect(session.toggleTorchCount, 1);
        expect(find.byIcon(Icons.flash_on_rounded), findsOneWidget);

        // Zero fake buttons or pre-scan payment form inputs
        expect(find.textContaining('Simulate'), findsNothing);
        expect(find.textContaining('Sharma Tea'), findsNothing);
        expect(find.textContaining('Cafe Bistro'), findsNothing);
        expect(find.text('Paper Bill OCR'), findsNothing);
        expect(find.text('Payee Details'), findsNothing);
        expect(find.byType(TextField), findsNothing);
      },
    );

    testWidgets(
      'handles permission denied, permanently denied settings action, and camera init error retry',
      (tester) async {
        setPhoneViewport(tester);

        // 1. Denied -> Retry granted
        final deniedSession = _TestQrScannerSession(
          currentPermission: QrCameraPermissionStatus.denied,
          permissionAfterRequest: QrCameraPermissionStatus.denied,
        );
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('perm_denied_app'),
            home: ScanAndPayScreen(
              onBack: () {},
              scannerSessionFactory: () => deniedSession,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Camera Permission Needed'), findsOneWidget);
        expect(find.text('Allow Camera'), findsOneWidget);
        expect(deniedSession.startCount, 0);

        deniedSession.permissionAfterRequest = QrCameraPermissionStatus.granted;
        await tester.tap(find.text('Allow Camera'));
        await tester.pumpAndSettle();
        expect(deniedSession.startCount, 1);
        expect(
          find.byKey(const Key('live_camera_preview_surface')),
          findsOneWidget,
        );

        // 2. Permanently denied -> Open System Settings button invokes settings
        final permDeniedSession = _TestQrScannerSession(
          currentPermission: QrCameraPermissionStatus.permanentlyDenied,
        );
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('perm_perm_denied_app'),
            home: ScanAndPayScreen(
              onBack: () {},
              scannerSessionFactory: () => permDeniedSession,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Camera Access Disabled'), findsOneWidget);
        expect(find.text('Open System Settings'), findsOneWidget);
        await tester.tap(find.text('Open System Settings'));
        await tester.pumpAndSettle();
        expect(permDeniedSession.openSettingsCount, 1);

        // 3. Camera hardware initialization failure + Retry recovery
        final failingSession = _TestQrScannerSession()..failStart = true;
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('cam_error_app'),
            home: ScanAndPayScreen(
              onBack: () {},
              scannerSessionFactory: () => failingSession,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Unable to Open Camera'), findsOneWidget);
        failingSession.failStart = false;
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(failingSession.startCount, 1);
        expect(
          find.byKey(const Key('live_camera_preview_surface')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'rejects unsupported QR codes, ignores duplicate callbacks, handles lifecycle & disposal',
      (tester) async {
        setPhoneViewport(tester);
        final session = _TestQrScannerSession();

        await tester.pumpWidget(
          MaterialApp(
            home: ScanAndPayScreen(
              onBack: () {},
              scannerSessionFactory: () => session,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Unsupported QR payload pauses scanner and displays clear message + rescan
        session.emitQr('https://malicious.example.com/qr');
        await tester.pumpAndSettle();

        expect(session.pauseCount, 1);
        expect(find.text(UpiQrParser.unsupportedQrMessage), findsOneWidget);
        expect(find.byKey(const Key('qr_rescan_button')), findsOneWidget);

        // Duplicate detections while locked are ignored without reopening/crashing
        session.emitQr('upi://pay?pa=second@upi&pn=Second&cu=INR');
        await tester.pumpAndSettle();
        expect(find.text('Confirm UPI Payment'), findsNothing);

        // Scan Again unlocks and restarts camera
        await tester.tap(find.byKey(const Key('qr_rescan_button')));
        await tester.pumpAndSettle();
        expect(find.text(UpiQrParser.unsupportedQrMessage), findsNothing);
        expect(session.startCount, 2);

        // Background pause & foreground resume lifecycle
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(session.pauseCount, 2);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(session.startCount, 3);

        // Disposing screen disposes camera controller cleanly
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(session.disposeCount, 1);
      },
    );

    testWidgets(
      'fixed-amount QR locks amount, while missing-amount QR validates input and waits for explicit payment confirmation before recording split expense',
      (tester) async {
        setPhoneViewport(tester);

        // A) Fixed-amount QR prefill & read-only enforcement
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('fixed_amt_confirm'),
            home: UpiPaymentConfirmationScreen(
              payload: const UpiPaymentPayload(
                payeeVpa: 'bakery@okhdfcbank',
                payeeName: 'Artisan Bakery',
                amount: 425.00,
                currency: 'INR',
                transactionRef: 'ORD42',
              ),
              upiLauncher: (_) async => true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Artisan Bakery'), findsOneWidget);
        expect(find.text('bakery@okhdfcbank'), findsOneWidget);
        expect(find.text('Set by QR'), findsOneWidget);
        expect(
          find.text('This QR includes a fixed payment amount.'),
          findsOneWidget,
        );
        final fixedEditable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('upi_amount_input')),
            matching: find.byType(EditableText),
          ),
        );
        expect(fixedEditable.readOnly, isTrue);
        expect(fixedEditable.controller.text, '425.00');

        // B) Missing-amount QR validates min amount, external UPI cancellation, then split group write
        final beforeExpenses = mockExpense.expenses.length;
        Uri? capturedUri;
        bool callbackCalled = false;

        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('editable_amt_confirm'),
            home: UpiPaymentConfirmationScreen(
              payload: const UpiPaymentPayload(
                payeeVpa: 'cab@ybl',
                payeeName: 'Metro Cab',
                minimumAmount: 100.0,
                currency: 'INR',
              ),
              upiLauncher: (uri) async {
                capturedUri = uri;
                return false; // Simulate no UPI handler on emulator / cancelled
              },
              onPaymentRecorded: (_) => callbackCalled = true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Enter Amount'), findsOneWidget);

        // Below minimum -> rejected by validation
        await tester.enterText(find.byKey(const Key('upi_amount_input')), '50');
        await tester.tap(find.byKey(const Key('continue_to_upi_button')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Minimum amount for this QR is'),
          findsOneWidget,
        );
        expect(capturedUri, isNull);

        // Valid amount -> launches UPI URI, still does NOT record expense automatically
        await tester.enterText(
          find.byKey(const Key('upi_amount_input')),
          '320',
        );
        await tester.tap(find.byKey(const Key('continue_to_upi_button')));
        await tester.pumpAndSettle();

        expect(capturedUri, isNotNull);
        expect(capturedUri!.queryParameters['am'], '320.00');
        expect(mockExpense.expenses.length, beforeExpenses);
        expect(find.text('Could Not Open a UPI App'), findsOneWidget);

        // Cancel confirmation -> back to review with zero expense created
        await tester.tap(
          find.byKey(const Key('cancel_payment_confirmation_button')),
        );
        await tester.pumpAndSettle();
        expect(mockExpense.expenses.length, beforeExpenses);
        expect(
          find.text('Payment not confirmed. No expense was recorded.'),
          findsOneWidget,
        );

        // Dismiss snackbar cleanly before tapping action buttons underneath
        ScaffoldMessenger.of(
          tester.element(find.byType(UpiPaymentConfirmationScreen)),
        ).hideCurrentSnackBar();
        await tester.pumpAndSettle();

        // Launch again & explicitly confirm completion -> split in group -> records via ExpenseRepository
        await tester.ensureVisible(
          find.byKey(const Key('continue_to_upi_button')),
        );
        await tester.tap(find.byKey(const Key('continue_to_upi_button')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('confirm_payment_completed_button')),
        );
        await tester.tap(
          find.byKey(const Key('confirm_payment_completed_button')),
        );
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('record_upi_expense_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('record_upi_expense_button')));
        await tester.pumpAndSettle();

        expect(callbackCalled, isTrue);
        expect(mockExpense.expenses.length, beforeExpenses + 1);
        expect(mockExpense.expenses.first.totalAmount, 320.0);
        expect(mockExpense.expenses.first.currency, 'INR');
      },
    );

    testWidgets(
      'ScanAndPayScreen handles concurrent lifecycle resume during permission prompt, disposes on back, and reopens cleanly without restart',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        late _TestQrScannerSession firstSession;
        firstSession =
            _TestQrScannerSession(
                currentPermission: QrCameraPermissionStatus.denied,
                permissionAfterRequest: QrCameraPermissionStatus.granted,
              )
              ..onRequestPermissionHook = () async {
                // Simulate Android closing system permission dialog -> app resumes concurrently
                tester.binding.handleAppLifecycleStateChanged(
                  AppLifecycleState.resumed,
                );
              };
        final secondSession = _TestQrScannerSession(
          currentPermission: QrCameraPermissionStatus.granted,
        );

        int buildCount = 0;
        Future<void> launchScanner(BuildContext context) {
          return Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (ctx) => ScanAndPayScreen(
                onBack: () => Navigator.of(ctx).pop(),
                scannerSessionFactory: () {
                  buildCount++;
                  return buildCount == 1 ? firstSession : secondSession;
                },
              ),
            ),
          );
        }

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => launchScanner(context),
                    child: const Text('Open Scanner'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // First open: runtime permission transitions denied -> granted with resumed event in flight
        await tester.tap(find.text('Open Scanner'));
        await tester.pumpAndSettle();

        expect(firstSession.startCount, 1);
        expect(
          find.byKey(const Key('live_camera_preview_surface')),
          findsOneWidget,
        );
        expect(
          find.text('Align a UPI QR code within the frame'),
          findsOneWidget,
        );
        expect(find.text('Unable to Open Camera'), findsNothing);

        // Close scanner via back button and verify clean disposal
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(firstSession.disposeCount, 1);
        expect(find.text('Open Scanner'), findsOneWidget);

        // Immediately reopen Scan & Pay in same session without app restart
        await tester.tap(find.text('Open Scanner'));
        await tester.pumpAndSettle();

        expect(secondSession.startCount, 1);
        expect(
          find.byKey(const Key('live_camera_preview_surface')),
          findsOneWidget,
        );
        expect(find.text('Unable to Open Camera'), findsNothing);
      },
    );
  });
}
