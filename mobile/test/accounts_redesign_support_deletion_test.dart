import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/models/entitlement_model.dart';
import 'package:evenbill/core/models/user_model.dart';
import 'package:evenbill/core/network/api_client.dart';
import 'package:evenbill/core/network/token_storage.dart';
import 'package:evenbill/core/repositories/support_repository.dart';
import 'package:evenbill/core/services/avatar_resolver.dart';
import 'package:evenbill/core/services/push_notification_service.dart';
import 'package:evenbill/core/services/qr_scanner_controller.dart';
import 'package:evenbill/core/theme/app_theme.dart';
import 'package:evenbill/core/widgets/avatars/user_avatar.dart';
import 'package:evenbill/core/widgets/dialogs/evenbill_bottom_sheet.dart';
import 'package:evenbill/features/voice/evenbill_voice_screen.dart';
import 'package:evenbill/screens/payments/scan_and_pay_screen.dart';
import 'package:evenbill/screens/profile/profile_settings_screen.dart';
import 'package:evenbill/screens/settings/delete_account_flow_sheet.dart';
import 'package:evenbill/screens/settings/report_problem_screen.dart';
import 'package:evenbill/screens/shell/app_navigation_shell.dart';
import 'package:evenbill/screens/subscription/pro_paywall_screen.dart';

import 'mocks/mock_repositories.dart';

// Minimal valid 1x1 transparent PNG
const List<int> _kTestPngBytes = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, //
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, //
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, //
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, //
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00, //
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, //
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, //
  0x42, 0x60, 0x82, //
];

class _IdleFreeScannerSession implements QrScannerSession {
  int checkPermissionCalls = 0;
  int requestPermissionCalls = 0;
  int startCalls = 0;
  final StreamController<String> _stream = StreamController<String>.broadcast();
  final ValueNotifier<bool> _torch = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _torchAvail = ValueNotifier<bool>(false);

  @override
  Stream<String> get qrPayloads => _stream.stream;

  @override
  ValueListenable<bool> get torchEnabled => _torch;

  @override
  ValueListenable<bool> get torchAvailable => _torchAvail;

  @override
  Future<QrCameraPermissionStatus> checkPermission() async {
    checkPermissionCalls++;
    return QrCameraPermissionStatus.granted;
  }

  @override
  Future<QrCameraPermissionStatus> requestPermission() async {
    requestPermissionCalls++;
    return QrCameraPermissionStatus.granted;
  }

  @override
  Future<bool> openDeviceSettings() async => true;

  @override
  Future<void> start() async {
    startCalls++;
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> toggleTorch() async {}

  @override
  Widget buildPreview({
    required BuildContext context,
    Rect? scanWindow,
    Widget Function(BuildContext, String message)? errorBuilder,
  }) => const SizedBox.shrink();

  @override
  Future<void> dispose() async {
    await _stream.close();
    _torch.dispose();
    _torchAvail.dispose();
  }
}

class _DelayedSubscriptionRepository extends MockSubscriptionRepository {
  Completer<EntitlementModel>? pendingCompleter;

  @override
  Future<EntitlementModel> getEntitlements() async {
    if (pendingCompleter != null && !pendingCompleter!.isCompleted) {
      return pendingCompleter!.future;
    }
    return super.getEntitlements();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  late InMemoryTokenStorage tokenStorage;
  late MockAuthRepository mockAuth;
  late MockGroupRepository mockGroup;
  late MockExpenseRepository mockExpense;
  late MockSettlementRepository mockSettlement;
  late MockFriendRepository mockFriend;
  late MockActivityRepository mockActivity;
  late _DelayedSubscriptionRepository mockSub;
  late MockNotificationRepository mockNotification;
  late MockSupportRepository mockSupport;

  setUp(() {
    PushNotificationService.resetForTesting();
    PushNotificationService.setSnapshotForTesting(
      const PushNotificationSnapshot(
        status: PushNotificationStatus.pushDeliveryActive,
        detailMessage: 'Push notifications active',
        clientConfigured: true,
        backendConfigured: true,
        hasPermission: true,
      ),
    );
    tokenStorage = InMemoryTokenStorage();
    mockAuth = MockAuthRepository(tokenStorage: tokenStorage)
      ..currentUser = const UserModel(
        id: 'u_pro_1',
        email: 'abhay@evenbill.app',
        fullName: 'Abhay Sharma',
        defaultCurrency: 'INR',
        isPro: true,
        isVerified: true,
        hasPassword: true,
        authProviders: ['email'],
        googleAvatarUrl: 'https://lh3.googleusercontent.com/a/abhay_google',
        uploadedAvatarUrl: 'https://evenbill.test/media/uploaded_photo.png',
        avatarUrl: 'https://supabase.test/storage/generic_avatar.png',
      );
    mockGroup = MockGroupRepository();
    mockExpense = MockExpenseRepository();
    mockSettlement = MockSettlementRepository();
    mockFriend = MockFriendRepository();
    mockActivity = MockActivityRepository();
    mockSub = _DelayedSubscriptionRepository();
    mockNotification = MockNotificationRepository();
    mockSupport = MockSupportRepository();

    Injection.setMockRepositories(
      tokens: tokenStorage,
      auth: mockAuth,
      group: mockGroup,
      expense: mockExpense,
      settlement: mockSettlement,
      friend: mockFriend,
      activity: mockActivity,
      subscription: mockSub,
      notification: mockNotification,
      support: mockSupport,
    );
    Injection.dataCache.bindOwner(mockAuth.currentUser.id);
    Injection.dataCache.setProfile(mockAuth.currentUser);
  });

  tearDown(() {
    PushNotificationService.resetForTesting();
    Injection.reset();
  });

  test('AvatarResolver follows strict 4-tier priority order', () {
    const withGoogle = UserModel(
      id: 'u1',
      email: 'a@test.com',
      fullName: 'Abhay Sharma',
      googleAvatarUrl: 'https://lh3.googleusercontent.com/a/google.jpg',
      uploadedAvatarUrl: 'https://api.evenbill.app/users/avatar/u1/pic.jpg',
      avatarUrl: 'https://supabase.co/storage/avatar.jpg',
    );
    expect(AvatarResolver.resolveCandidates(withGoogle), [
      'https://lh3.googleusercontent.com/a/google.jpg',
      'https://api.evenbill.app/users/avatar/u1/pic.jpg',
      'https://supabase.co/storage/avatar.jpg',
    ]);

    const uploadedOnly = UserModel(
      id: 'u2',
      email: 'b@test.com',
      fullName: 'Rohan Verma',
      uploadedAvatarUrl: 'https://api.evenbill.app/users/avatar/u2/pic.jpg',
      avatarUrl: 'https://supabase.co/storage/fallback.jpg',
    );
    expect(AvatarResolver.resolveCandidates(uploadedOnly), [
      'https://api.evenbill.app/users/avatar/u2/pic.jpg',
      'https://supabase.co/storage/fallback.jpg',
    ]);

    const supabaseOnly = UserModel(
      id: 'u3',
      email: 'c@test.com',
      fullName: 'Neha Rao',
      avatarUrl: 'https://supabase.co/storage/sb_only.jpg',
    );
    expect(AvatarResolver.resolveCandidates(supabaseOnly), [
      'https://supabase.co/storage/sb_only.jpg',
    ]);

    const noAvatar = UserModel(
      id: 'u4',
      email: 'd@test.com',
      fullName: 'Maya Nair',
      avatarUrl: 'not-a-valid-url',
    );
    expect(AvatarResolver.resolveCandidates(noAvatar), isEmpty);
  });

  testWidgets(
    'UserAvatar falls back cleanly to initials when URL is absent or fails',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: UserAvatar(
              name: 'Maya Nair',
              imageUrl: 'invalid-url',
              size: 52,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('MN'), findsOneWidget);
    },
  );

  testWidgets(
    'Accounts screen displays Pro profile card, hides Bank Sandbox Preview, and persists Show more expansion',
    (tester) async {
      final proEnt = MockSubscriptionRepository.pro().currentEntitlement;
      mockSub.currentEntitlement = proEnt;
      Injection.dataCache.setEntitlement(proEnt);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: ProfileSettingsScreen(
            currentThemeMode: ThemeMode.light,
            onThemeChanged: (_) {},
            onOpenPaywall: () {},
            onSignOut: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Top profile identity card + Pro badge + verified indicator + Edit
      expect(find.text('Abhay Sharma'), findsOneWidget);
      expect(find.text('abhay@evenbill.app'), findsOneWidget);
      expect(find.byKey(const Key('accounts_pro_badge')), findsOneWidget);
      expect(find.byKey(const Key('edit_profile_button')), findsOneWidget);

      // Bank Transaction Import Sandbox Preview is removed
      expect(find.text('Bank Transaction Import'), findsNothing);
      expect(find.text('Sandbox Preview'), findsNothing);

      // Privacy & Security + Legal hidden under "Show more" initially
      expect(find.text('PRIVACY & SECURITY'), findsNothing);
      expect(find.text('LEGAL'), findsNothing);
      expect(find.text('Privacy Policy'), findsNothing);

      // Tap "Show more" to expand Privacy & Security + Legal
      await tester.scrollUntilVisible(
        find.byKey(const Key('accounts_show_more_toggle')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('accounts_show_more_toggle')));
      await tester.pumpAndSettle();

      expect(find.text('Show less'), findsOneWidget);
      expect(find.text('PRIVACY & SECURITY'), findsOneWidget);
      expect(
        find.byKey(const Key('accounts_privacy_data_tile')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('accounts_permissions_sessions_tile')),
        findsOneWidget,
      );
      expect(find.text('LEGAL'), findsOneWidget);

      // Rebuild widget to verify session persistence via AppDataCache.accountsShowMoreExpanded
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('rebuilt_accounts'),
          theme: AppTheme.lightTheme,
          home: ProfileSettingsScreen(
            currentThemeMode: ThemeMode.light,
            onThemeChanged: (_) {},
            onOpenPaywall: () {},
            onSignOut: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(Injection.dataCache.accountsShowMoreExpanded, isTrue);
      await tester.scrollUntilVisible(
        find.text('PRIVACY & SECURITY'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('PRIVACY & SECURITY'), findsOneWidget);
    },
  );

  testWidgets(
    'ReportProblemScreen validates inputs, previews/removes screenshots, rejects bad files, and confirms with reference code',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: ReportProblemScreen(
            supportRepositoryOverride: mockSupport,
            pickImagesOverride: () async => <SupportAttachmentDraft>[
              const SupportAttachmentDraft(
                fileName: 'receipt_bug.png',
                mimeType: 'image/png',
                bytes: _kTestPngBytes,
              ),
              const SupportAttachmentDraft(
                fileName: 'bad_vector.svg',
                mimeType: 'image/svg+xml',
                bytes: <int>[1, 2, 3],
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Empty submit shows validation errors without network write
      await tester.scrollUntilVisible(
        find.byKey(const Key('report_submit_btn')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const Key('report_submit_btn')));
      await tester.pumpAndSettle();
      expect(
        find.text('Enter a concise title (at least 4 characters).'),
        findsOneWidget,
      );
      expect(
        find.text('Describe what happened in at least 10 characters.'),
        findsOneWidget,
      );
      expect(mockSupport.reports, isEmpty);

      // Attach valid PNG + unsupported SVG from gallery picker override
      await tester.scrollUntilVisible(
        find.byKey(const Key('report_add_screenshots_btn')),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const Key('report_add_screenshots_btn')));
      await tester.pumpAndSettle();

      // PNG accepted and thumbnail size label rendered; SVG skipped cleanly
      expect(find.text('1 KB'), findsOneWidget);
      expect(find.textContaining('Skipped: bad_vector.svg'), findsOneWidget);

      // Fill title + description and submit
      await tester.scrollUntilVisible(
        find.byKey(const Key('report_title_field')),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(
        find.byKey(const Key('report_title_field')),
        'Settlement split button misaligned',
      );
      await tester.enterText(
        find.byKey(const Key('report_description_field')),
        'On small screen, the settle button wraps tightly under balance text.',
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('report_submit_btn')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const Key('report_submit_btn')));
      await tester.pumpAndSettle();

      expect(mockSupport.reports.length, 1);
      expect(mockSupport.reports.first.attachments.length, 1);
      expect(find.text('Problem Report Submitted'), findsOneWidget);
      expect(find.byKey(const Key('report_reference_code')), findsOneWidget);
      expect(find.textContaining('EB-SUP-'), findsOneWidget);

      // Past reports sheet opens as bottom-to-top sheet
      await tester.tap(find.byKey(const Key('report_past_reports_btn')));
      await tester.pumpAndSettle();
      expect(find.byType(EvenBillBottomSheetContainer), findsOneWidget);
      expect(find.text('Settlement split button misaligned'), findsWidgets);
    },
  );

  testWidgets(
    'showDeleteAccountFlowSheet runs 3-step bottom-sheet flow, guards DELETE + password, and shows inline error before deleting',
    (tester) async {
      bool exportTriggered = false;
      String? deletedPassword;
      String? deletedReason;
      bool shouldFailPassword = true;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () {
                    unawaited(
                      showDeleteAccountFlowSheet(
                        context: context,
                        user: mockAuth.currentUser,
                        onExportDataRequested: () => exportTriggered = true,
                        onConfirmDelete:
                            ({
                              required String confirmationText,
                              String? password,
                              String? reason,
                            }) async {
                              if (shouldFailPassword) {
                                throw ApiException(
                                  'Incorrect password provided.',
                                  statusCode: 401,
                                );
                              }
                              deletedPassword = password;
                              deletedReason = reason;
                            },
                      ),
                    );
                  },
                  child: const Text('Start Delete'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Start Delete'));
      await tester.pumpAndSettle();

      // Step 1: Consequences & export shortcut inside bottom sheet (zero AlertDialog)
      expect(find.byType(EvenBillBottomSheetContainer), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.text('Export My Data First'));
      await tester.pumpAndSettle();
      expect(exportTriggered, isTrue);
      expect(find.byType(EvenBillBottomSheetContainer), findsNothing);

      // Re-open delete sheet to complete all 3 confirmation steps
      await tester.tap(find.text('Start Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('delete_step0_continue_btn')));
      await tester.pumpAndSettle();

      // Step 2: Must type exact DELETE + optional reason
      final continueStep1 = tester.widget<ElevatedButton>(
        find.byKey(const Key('delete_step1_continue_btn')),
      );
      expect(continueStep1.onPressed, isNull);
      await tester.enterText(
        find.byKey(const Key('delete_account_confirm_input')),
        'DELETE',
      );
      await tester.enterText(
        find.widgetWithText(
          TextField,
          'Optional Feedback (Why are you leaving?)',
        ),
        'Switching accounts',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('delete_step1_continue_btn')));
      await tester.pumpAndSettle();

      // Step 3: Password error stays inline; valid submit completes
      await tester.enterText(
        find.byKey(const Key('delete_account_password_input')),
        'WrongPass!',
      );
      await tester.tap(find.byKey(const Key('delete_account_final_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Incorrect password provided.'), findsOneWidget);
      expect(deletedPassword, isNull);

      shouldFailPassword = false;
      await tester.enterText(
        find.byKey(const Key('delete_account_password_input')),
        'ValidPass123!',
      );
      await tester.tap(find.byKey(const Key('delete_account_final_btn')));
      await tester.pumpAndSettle();

      expect(deletedPassword, 'ValidPass123!');
      expect(deletedReason, 'Switching accounts');
      expect(find.byType(EvenBillBottomSheetContainer), findsNothing);
    },
  );

  testWidgets(
    'Shared confirmation & options popups use standardized bottom sheets',
    (tester) async {
      String? pickedOption;
      bool? confirmed;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: [
                  ElevatedButton(
                    onPressed: () async {
                      confirmed = await showEvenBillConfirmationSheet(
                        context: context,
                        title: 'Confirm Action',
                        message: 'Proceed with test action?',
                        confirmLabel: 'Confirm',
                        icon: Icons.help_outline_rounded,
                      );
                    },
                    child: const Text('Open Confirm'),
                  ),
                  ElevatedButton(
                    onPressed: () async {
                      pickedOption = await showEvenBillOptionsSheet<String>(
                        context: context,
                        title: 'Pick Mode',
                        options: const [
                          EvenBillSheetOption(
                            value: 'opt_a',
                            label: 'Option Alpha',
                          ),
                        ],
                      );
                    },
                    child: const Text('Open Options'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Confirm'));
      await tester.pumpAndSettle();
      expect(find.byType(EvenBillBottomSheetContainer), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(confirmed, isTrue);

      await tester.tap(find.text('Open Options'));
      await tester.pumpAndSettle();
      expect(find.byType(EvenBillBottomSheetContainer), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.text('Option Alpha'));
      await tester.pumpAndSettle();
      expect(pickedOption, 'opt_a');
    },
  );

  testWidgets(
    'AppNavigationShell hides Voice & Scan & Pay when loading or Free without flicker, keeps Add Expense, and reveals on Pro',
    (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final pending = Completer<EntitlementModel>();
      mockSub.pendingCompleter = pending;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: AppNavigationShell(
            currentThemeMode: ThemeMode.light,
            onThemeChanged: (_) {},
            onSignOut: () {},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // Loading/unresolved entitlement fails closed -> ZERO flicker of Pro buttons
      expect(find.byKey(const Key('voice_fab')), findsNothing);
      expect(find.text('Scan & Pay'), findsNothing);

      // Resolve as FREE plan -> Voice & Scan & Pay stay hidden, Add Expense remains visible
      pending.complete(mockSub.currentEntitlement);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('voice_fab')), findsNothing);
      expect(find.text('Scan & Pay'), findsNothing);
      expect(find.byKey(const Key('add_expense_fab')), findsOneWidget);

      // Upgrade via live DataCache notification -> Voice FAB & Scan & Pay appear cleanly
      final proEnt = MockSubscriptionRepository.pro().currentEntitlement;
      mockSub.currentEntitlement = proEnt;
      Injection.dataCache.setEntitlement(proEnt);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('voice_fab')), findsOneWidget);
      expect(find.text('Scan & Pay'), findsOneWidget);
      expect(find.byKey(const Key('add_expense_fab')), findsOneWidget);
    },
  );

  testWidgets(
    'Direct route mounts of EvenBillVoiceScreen & ScanAndPayScreen fail closed to ProPaywallScreen for Free users without initializing camera',
    (tester) async {
      final freeScanner = _IdleFreeScannerSession();

      // Free ScanAndPayScreen -> Paywall rendered, zero camera check/request/start
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: ScanAndPayScreen(
            onBack: () {},
            scannerSessionFactory: () => freeScanner,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ProPaywallScreen), findsOneWidget);
      expect(find.text('EvenBill Pro'), findsOneWidget);
      expect(freeScanner.checkPermissionCalls, 0);
      expect(freeScanner.requestPermissionCalls, 0);
      expect(freeScanner.startCalls, 0);

      // Free EvenBillVoiceScreen -> Paywall rendered instead of Voice controls
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('free_voice_direct'),
          theme: AppTheme.lightTheme,
          home: EvenBillVoiceScreen(onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ProPaywallScreen), findsOneWidget);
      expect(find.byKey(const Key('voice_start_button')), findsNothing);
    },
  );
}
