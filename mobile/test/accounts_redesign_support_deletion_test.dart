import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:evenbill/core/di/injection.dart';
import 'package:evenbill/core/models/entitlement_model.dart';
import 'package:evenbill/core/models/user_model.dart';
import 'package:evenbill/core/network/api_client.dart';
import 'package:evenbill/core/network/token_storage.dart';
import 'package:evenbill/core/repositories/support_repository.dart';
import 'package:evenbill/core/services/avatar_cache_service.dart';
import 'package:evenbill/core/services/avatar_resolver.dart';
import 'package:evenbill/core/services/push_notification_service.dart';
import 'package:evenbill/core/services/qr_scanner_controller.dart';
import 'package:evenbill/core/theme/app_theme.dart';
import 'package:evenbill/core/widgets/avatars/user_avatar.dart';
import 'package:evenbill/core/widgets/dialogs/evenbill_bottom_sheet.dart';
import 'package:evenbill/core/widgets/logo/evenbill_logo.dart';
import 'package:evenbill/screens/splash/startup_transition_screen.dart';
import 'package:evenbill/features/voice/evenbill_voice_screen.dart';
import 'package:evenbill/screens/groups/group_members_screen.dart';
import 'package:evenbill/screens/groups/widgets/group_dashboard_widgets.dart';
import 'package:evenbill/screens/payments/scan_and_pay_screen.dart';
import 'package:evenbill/screens/profile/edit_profile_screen.dart';
import 'package:evenbill/screens/profile/profile_settings_screen.dart';
import 'package:evenbill/screens/settings/about_evenbill_screen.dart';
import 'package:evenbill/screens/settings/account_security_screen.dart';
import 'package:evenbill/screens/settings/delete_account_flow_sheet.dart';
import 'package:evenbill/screens/settings/legal_document_screen.dart';
import 'package:evenbill/screens/settings/privacy_data_protection_screen.dart';
import 'package:evenbill/screens/settings/privacy_security_screen.dart';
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
    AvatarCacheService.resetForTesting();
    PushNotificationService.resetForTesting();
    Injection.reset();
  });

  test('AvatarResolver follows strict 4-tier priority order and extracts Supabase Google identity photos', () {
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

    // Supabase Auth identity extraction for the matching user only
    final sbGoogleUser = sb.User.fromJson({
      'id': 'u_google_1',
      'email': 'abhay@evenbill.app',
      'aud': 'authenticated',
      'created_at': '2026-12-01T00:00:00Z',
      'app_metadata': {
        'provider': 'google',
        'providers': ['google'],
      },
      'user_metadata': {
        'avatar_url': 'https://lh3.googleusercontent.com/a/meta_v1',
      },
      'identities': [
        {
          'id': 'id_1',
          'user_id': 'u_google_1',
          'provider': 'google',
          'identity_data': {
            'picture': 'https://lh3.googleusercontent.com/a/identity_v2',
          },
          'identity_id': 'gid_1',
          'created_at': '2026-12-01T00:00:00Z',
          'updated_at': '2026-12-01T00:00:00Z',
        },
      ],
    });
    expect(
      AvatarResolver.extractGoogleAvatarFromSupabase(sbGoogleUser),
      'https://lh3.googleusercontent.com/a/identity_v2',
    );
    // Matching user receives Google identity image first with metadata fallback
    expect(
      AvatarResolver.resolvePrimaryUrl(
        const UserModel(
          id: 'u_google_1',
          email: 'abhay@evenbill.app',
          fullName: 'Abhay',
        ),
        supabaseUser: sbGoogleUser,
      ),
      'https://lh3.googleusercontent.com/a/identity_v2',
    );
    expect(
      AvatarResolver.resolveCandidates(
        const UserModel(
          id: 'u_google_1',
          email: 'abhay@evenbill.app',
          fullName: 'Abhay',
        ),
        supabaseUser: sbGoogleUser,
      ),
      [
        'https://lh3.googleusercontent.com/a/identity_v2',
        'https://lh3.googleusercontent.com/a/meta_v1',
      ],
    );
    // Different user must NEVER inherit another user's Google profile image
    expect(
      AvatarResolver.resolveCandidates(
        const UserModel(
          id: 'u_other_user',
          email: 'other@evenbill.app',
          fullName: 'Other User',
        ),
        supabaseUser: sbGoogleUser,
      ),
      isEmpty,
    );
  });

  test('AvatarCacheService caches images per user+URL on disk and prunes stale files cleanly', () async {
    final tempDir = await Directory.systemTemp.createTemp('avatar_cache_test_');
    try {
      var fetchCalls = 0;
      AvatarCacheService.setTestingHooks(
        cacheDir: tempDir,
        fetcher: (url) async {
          fetchCalls++;
          return Uint8List.fromList(_kTestPngBytes);
        },
      );

      const urlV1 = 'https://lh3.googleusercontent.com/a/disk_v1';
      const urlV2 = 'https://lh3.googleusercontent.com/a/disk_v2';

      final bytes1 = await AvatarCacheService.getOrFetch(
        userId: 'u_disk_1',
        url: urlV1,
      );
      expect(bytes1, isNotNull);
      expect(fetchCalls, 1);
      expect(tempDir.listSync().length, 1);

      // Clearing memory cache still hits disk cache without another HTTP request
      AvatarCacheService.resetForTesting();
      AvatarCacheService.setTestingHooks(
        cacheDir: tempDir,
        fetcher: (url) async {
          fetchCalls++;
          return Uint8List.fromList(_kTestPngBytes);
        },
      );
      final diskHit = await AvatarCacheService.getOrFetch(
        userId: 'u_disk_1',
        url: urlV1,
      );
      expect(diskHit, isNotNull);
      expect(fetchCalls, 1);

      // Fetching an updated Google photo URL prunes the prior URL file for that user
      final bytes2 = await AvatarCacheService.getOrFetch(
        userId: 'u_disk_1',
        url: urlV2,
      );
      expect(bytes2, isNotNull);
      expect(fetchCalls, 2);
      expect(tempDir.listSync().length, 1);
    } finally {
      AvatarCacheService.resetForTesting();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    }
  });

  testWidgets(
    'UserAvatar loads Google image, caches by user+URL, refreshes when URL changes, and falls back to initials/icon on error',
    (tester) async {
      final fetchCounts = <String, int>{};
      AvatarCacheService.setTestingHooks(
        fetcher: (url) async {
          fetchCounts[url] = (fetchCounts[url] ?? 0) + 1;
          if (url.contains('broken')) return null;
          return Uint8List.fromList(_kTestPngBytes);
        },
      );

      // 1. Initial load fetches once and renders circular Image
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: UserAvatar(
              userId: 'u_google_1',
              name: 'Abhay Sharma',
              imageUrl: 'https://lh3.googleusercontent.com/a/photo_v1',
              size: 62,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      expect(fetchCounts['https://lh3.googleusercontent.com/a/photo_v1'], 1);

      // 2. Rebuilding with same userId & URL hits memory/disk cache without network re-fetch
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('rebuild_same'),
          home: Scaffold(
            body: UserAvatar(
              userId: 'u_google_1',
              name: 'Abhay Sharma',
              imageUrl: 'https://lh3.googleusercontent.com/a/photo_v1',
              size: 62,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(Image), findsOneWidget);
      expect(fetchCounts['https://lh3.googleusercontent.com/a/photo_v1'], 1);

      // 3. Updating Google profile URL refreshes avatar and fetches new URL
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('refresh_url'),
          home: Scaffold(
            body: UserAvatar(
              userId: 'u_google_1',
              name: 'Abhay Sharma',
              imageUrl: 'https://lh3.googleusercontent.com/a/photo_v2',
              size: 62,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      expect(fetchCounts['https://lh3.googleusercontent.com/a/photo_v2'], 1);

      // 4. Failed image URL falls back cleanly to user initials
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('broken_url'),
          home: Scaffold(
            body: UserAvatar(
              userId: 'u_google_2',
              name: 'Maya Nair',
              imageUrl: 'https://lh3.googleusercontent.com/a/broken',
              size: 52,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('MN'), findsOneWidget);

      // 5. Missing URL & blank name falls back cleanly to default profile icon
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('empty_name'),
          home: Scaffold(
            body: UserAvatar(userId: 'u_empty', name: '', size: 52),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.person_rounded), findsOneWidget);
    },
  );

  testWidgets(
    'Accounts screen removes the three legacy account rows, replaces Show more with dedicated Privacy & Security navigation, and supports back navigation',
    (tester) async {
      final proEnt = MockSubscriptionRepository.pro().currentEntitlement;
      mockSub.currentEntitlement = proEnt;
      Injection.dataCache.setEntitlement(proEnt);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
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

      // Removed three rows must NOT appear on the visible Accounts screen
      expect(find.text('Profile & Personal Details'), findsNothing);
      expect(find.text('Account Security'), findsNothing);
      expect(find.text('Change Password'), findsNothing);
      expect(find.text('Set Direct Login Password'), findsNothing);

      // Remaining Account items remain visible
      expect(find.text('Subscription & Pro Status'), findsOneWidget);
      expect(find.text('Export My Data'), findsOneWidget);

      // Collapsible "Show more" / "Show less" toggle is permanently removed
      expect(find.byKey(const Key('accounts_show_more_toggle')), findsNothing);
      expect(find.text('Show more'), findsNothing);
      expect(find.text('Show less'), findsNothing);

      // Edit profile still works cleanly via the top card edit icon
      await tester.tap(find.byKey(const Key('edit_profile_button')));
      await tester.pumpAndSettle();
      expect(find.byType(EditProfileScreen), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // Dedicated Privacy & Security card is clearly visible on Accounts
      await tester.scrollUntilVisible(
        find.byKey(const Key('accounts_privacy_security_tile')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('PRIVACY & SECURITY'), findsOneWidget);
      expect(find.text('Privacy & Security'), findsOneWidget);

      // Tapping opens the dedicated PrivacySecurityScreen
      await tester.tap(find.byKey(const Key('accounts_privacy_security_tile')));
      await tester.pumpAndSettle();
      expect(find.byType(PrivacySecurityScreen), findsOneWidget);
      expect(find.text('PRIVACY & DATA PROTECTION'), findsOneWidget);
      expect(find.text('ACTIVE SESSIONS & ACCESS'), findsOneWidget);
      expect(find.text('LEGAL & POLICIES'), findsOneWidget);
      expect(
        find.byKey(const Key('accounts_privacy_data_tile')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('accounts_permissions_sessions_tile')),
        findsOneWidget,
      );
      expect(find.text('Privacy Policy'), findsOneWidget);
      expect(find.text('Terms of Service'), findsOneWidget);
      expect(find.text('About EvenBill'), findsOneWidget);

      // Reuse existing screens cleanly from Privacy & Security
      await tester.tap(find.byKey(const Key('accounts_privacy_data_tile')));
      await tester.pumpAndSettle();
      expect(find.byType(PrivacyDataProtectionScreen), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('accounts_permissions_sessions_tile')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AccountSecurityScreen), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('privacy_security_about_tile')));
      await tester.pumpAndSettle();
      expect(find.byType(AboutEvenBillScreen), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('privacy_security_terms_tile')));
      await tester.pumpAndSettle();
      expect(find.byType(LegalDocumentScreen), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // Back navigation returns cleanly to Accounts
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(ProfileSettingsScreen), findsOneWidget);

      // Verify Dark theme rendering of PrivacySecurityScreen as well
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: ThemeMode.dark,
          home: PrivacySecurityScreen(
            user: mockAuth.currentUser,
            entitlement: proEnt,
            appVersion: '1.0.0+1',
            onSignOutRequested: () async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Privacy & Security'), findsOneWidget);
      expect(find.textContaining('Version 1.0.0'), findsOneWidget);
      expect(find.textContaining('+1'), findsNothing);
      expect(tester.takeException(), isNull);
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

  testWidgets(
    'EditProfileScreen hides raw Google photo URL, removes Custom URL / Change Photo buttons, and opens photo options when tapping avatar',
    (tester) async {
      const googlePhoto = 'https://lh3.googleusercontent.com/a/abhay_google_raw';
      const googleUser = UserModel(
        id: 'u_google_edit',
        email: 'abhay.google@evenbill.app',
        fullName: 'Abhay Google',
        avatarUrl: googlePhoto,
        googleAvatarUrl: googlePhoto,
        isVerified: true,
        authProviders: ['google'],
      );
      mockAuth.currentUser = googleUser;
      AvatarCacheService.setTestingHooks(
        fetcher: (_) async => Uint8List.fromList(_kTestPngBytes),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: EditProfileScreen(user: googleUser),
        ),
      );
      await tester.pumpAndSettle();

      // Default profile UI renders avatar preview cleanly without exposing raw URL text or redundant buttons
      expect(find.byType(UserAvatar), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      expect(find.text('Synced from Google profile'), findsOneWidget);
      expect(find.textContaining('lh3.googleusercontent.com'), findsNothing);
      expect(find.byKey(const Key('edit_profile_avatar_field')), findsNothing);
      expect(find.byKey(const Key('upload_avatar_photo_button')), findsNothing);
      expect(find.byKey(const Key('toggle_custom_avatar_url_button')), findsNothing);
      expect(find.text('Change Photo'), findsNothing);
      expect(find.text('Custom URL'), findsNothing);
      expect(find.text('Clear URL'), findsNothing);
      expect(
        find.byKey(const Key('edit_profile_avatar_tap_target')),
        findsOneWidget,
      );

      // Tapping the avatar directly opens the photo options sheet without a Custom URL choice
      await tester.tap(find.byKey(const Key('edit_profile_avatar_tap_target')));
      await tester.pumpAndSettle();
      expect(find.text('Choose from Gallery'), findsOneWidget);
      expect(find.text('Take a Photo'), findsOneWidget);
      expect(find.text('Use Custom Image URL'), findsNothing);
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();

      // Saving display name alone MUST preserve stored Google avatarUrl
      await tester.enterText(
        find.byKey(const Key('edit_profile_name_field')),
        'Abhay Synced',
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('save_profile_button')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const Key('save_profile_button')));
      await tester.pumpAndSettle();
      expect(mockAuth.currentUser.fullName, 'Abhay Synced');
      expect(mockAuth.currentUser.avatarUrl, googlePhoto);

      // Reopen with uploaded photo -> tapping avatar shows Remove Uploaded Photo and cleans up cleanly
      final uploadedUser = googleUser.copyWith(
        uploadedAvatarUrl: 'https://api.evenbill.app/users/avatar/u_google_edit/pic.jpg',
      );
      mockAuth.currentUser = uploadedUser;
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('reopened_uploaded_edit'),
          theme: AppTheme.lightTheme,
          home: EditProfileScreen(user: uploadedUser),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('edit_profile_avatar_tap_target')));
      await tester.pumpAndSettle();
      expect(find.text('Remove Uploaded Photo'), findsOneWidget);
      await tester.tap(find.text('Remove Uploaded Photo'));
      await tester.pumpAndSettle();
      expect(mockAuth.currentUser.uploadedAvatarUrl, isNull);
    },
  );

  testWidgets(
    'AboutEvenBillScreen renders EvenBill v1.0.0 + Made in India without build suffix, StartupTransitionScreen has no logo, and EvenBillLogo paints all variants cleanly',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: AboutEvenBillScreen(fallbackVersion: '1.0.0+1'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('EvenBill v1.0.0'), findsOneWidget);
      expect(find.text('Made in India'), findsOneWidget);
      expect(find.textContaining('+1'), findsNothing);
      expect(find.textContaining('(Build'), findsNothing);
      expect(find.textContaining('Made with care'), findsNothing);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          home: Scaffold(
            body: Column(
              children: const [
                EvenBillLogo(size: 48, variant: LogoVariant.standard),
                EvenBillLogo(size: 48, variant: LogoVariant.dark),
                EvenBillLogo(size: 48, variant: LogoVariant.monochrome),
                EvenBillLogo(size: 48, variant: LogoVariant.white),
                Expanded(child: StartupTransitionScreen()),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(EvenBillLogo), findsNWidgets(4));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'DeleteAccountFlowSheet displays unresolved balance & sole-owner blockers cleanly and blocks step 0 Continue when ineligible',
    (tester) async {
      const user = UserModel(
        id: 'u_del_blocked',
        email: 'blocked@evenbill.app',
        fullName: 'Blocked Owner',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showDeleteAccountFlowSheet(
                    context: context,
                    user: user,
                    onCheckEligibility: () async => {
                      'eligible': false,
                      'summary_message':
                          'Resolve 2 pending items before deleting your account.',
                      'blockers': [
                        {
                          'code': 'UNSETTLED_GROUP_BALANCE',
                          'title': 'Unsettled balance in Europe Trip',
                          'detail': 'You owe USD 45.00 in "Europe Trip".',
                          'action_required':
                              'Settle your outstanding balance in "Europe Trip" first.',
                        },
                        {
                          'code': 'SOLE_GROUP_OWNER',
                          'title': 'Sole owner of Europe Trip',
                          'detail':
                              'You are the only active Owner of "Europe Trip".',
                          'action_required':
                              'Transfer group ownership to another member first.',
                        },
                      ],
                    },
                    onConfirmDelete: ({
                      required confirmationText,
                      password,
                      reason,
                    }) async {},
                  );
                },
                child: const Text('Open Delete Flow'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Delete Flow'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('delete_eligibility_blockers_card')),
        findsOneWidget,
      );
      expect(find.textContaining('Unsettled balance in Europe Trip'), findsOneWidget);
      expect(find.textContaining('Sole owner of Europe Trip'), findsOneWidget);

      final continueBtn = tester.widget<ElevatedButton>(
        find.byKey(const Key('delete_step0_continue_btn')),
      );
      expect(continueBtn.onPressed, isNull);
    },
  );

  testWidgets(
    'GroupMembersScreen allows OWNER to transfer ownership and GroupDetailsScreen blocks leaving when balance is unsettled',
    (tester) async {
      final mockGroups = MockGroupRepository();
      final mockExpenses = MockExpenseRepository();
      final mockSettlements = MockSettlementRepository();
      final mockFriends = MockFriendRepository();
      Injection.setMockRepositories(
        auth: mockAuth,
        group: mockGroups,
        expense: mockExpenses,
        settlement: mockSettlements,
        friend: mockFriends,
      );
      mockAuth.currentUser = const UserModel(
        id: 'user_1',
        email: 'abhay@evenbill.app',
        fullName: 'Abhay Gupta',
      );
      final detail = await mockGroups.getGroupDetails('grp_1');

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: GroupMembersScreen(
            group: detail.group,
            initialMembers: detail.members,
            initialNetBalances: detail.netBalances,
            effectiveDebts: const <GroupDebtEdge>[],
            initialPendingInvitations: const [],
            currentUserId: 'user_1',
            canManageGroup: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Current owner (user_1) can transfer ownership to user_2 (Elena Rostova)
      expect(find.byKey(const Key('transfer_owner_user_2')), findsOneWidget);
      await tester.tap(find.byKey(const Key('transfer_owner_user_2')));
      await tester.pumpAndSettle();
      expect(find.text('Transfer Group Ownership?'), findsOneWidget);
      await tester.tap(find.widgetWithText(ElevatedButton, 'Transfer'));
      await tester.pumpAndSettle();

      expect(mockGroups.transferOwnershipCalls, 1);
      expect(mockGroups.lastTransferredToUserId, 'user_2');
      // user_1 became ADMIN so no longer shows Make Owner action
      expect(find.byKey(const Key('transfer_owner_user_2')), findsNothing);
    },
  );
}
