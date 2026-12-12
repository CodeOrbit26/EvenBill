import '../network/api_client.dart';
import '../network/non_secret_storage.dart';
import '../network/token_storage.dart';
import '../services/app_data_cache.dart';
import '../services/currency_preference.dart';
import '../services/deep_link_service.dart';
import '../repositories/auth_repository.dart';
import '../repositories/group_repository.dart';
import '../repositories/expense_repository.dart';
import '../repositories/settlement_repository.dart';
import '../repositories/friend_repository.dart';
import '../repositories/activity_repository.dart';
import '../repositories/subscription_repository.dart';
import '../repositories/pro_repository.dart';
import '../repositories/notification_repository.dart';
import '../repositories/admin_repository.dart';
import '../repositories/support_repository.dart';

class Injection {
  static NonSecretStorage? _nonSecretStorage;
  static TokenStorage? _tokenStorage;
  static ApiClient? _apiClient;
  static CurrencyPreference? _currencyPreference;
  static AppDataCache? _dataCache;
  static DeepLinkService? _deepLinkService;
  static AuthRepository? _authRepository;
  static GroupRepository? _groupRepository;
  static ExpenseRepository? _expenseRepository;
  static SettlementRepository? _settlementRepository;
  static FriendRepository? _friendRepository;
  static ActivityRepository? _activityRepository;
  static SubscriptionRepository? _subscriptionRepository;
  static ProRepository? _proRepository;
  static NotificationRepository? _notificationRepository;
  static AdminRepository? _adminRepository;
  static SupportRepository? _supportRepository;

  static NonSecretStorage get nonSecretStorage =>
      _nonSecretStorage ??= NonSecretStorage();
  static TokenStorage get tokenStorage =>
      _tokenStorage ??= TokenStorage(nonSecretStorage: nonSecretStorage);
  static ApiClient get apiClient =>
      _apiClient ??= ApiClient(customTokenStorage: tokenStorage);
  static CurrencyPreference get currencyPreference =>
      _currencyPreference ??= CurrencyPreference(tokenStorage: tokenStorage);
  static AppDataCache get dataCache => _dataCache ??= AppDataCache();
  static DeepLinkService get deepLinkService =>
      _deepLinkService ??= DeepLinkService(storage: nonSecretStorage);

  static AuthRepository get authRepository => _authRepository ??=
      AuthRepository(apiClient: apiClient, tokenStorage: tokenStorage);

  static GroupRepository get groupRepository =>
      _groupRepository ??= GroupRepository(apiClient: apiClient);

  static ExpenseRepository get expenseRepository =>
      _expenseRepository ??= ExpenseRepository(apiClient: apiClient);

  static SettlementRepository get settlementRepository =>
      _settlementRepository ??= SettlementRepository(apiClient: apiClient);

  static FriendRepository get friendRepository =>
      _friendRepository ??= FriendRepository(apiClient: apiClient);

  static ActivityRepository get activityRepository =>
      _activityRepository ??= ActivityRepository(apiClient: apiClient);

  static SubscriptionRepository get subscriptionRepository =>
      _subscriptionRepository ??= SubscriptionRepository(apiClient: apiClient);

  static ProRepository get proRepository =>
      _proRepository ??= ProRepository(apiClient: apiClient);

  static NotificationRepository get notificationRepository =>
      _notificationRepository ??= NotificationRepository(apiClient: apiClient);

  static AdminRepository get adminRepository =>
      _adminRepository ??= AdminRepository(apiClient: apiClient);

  static SupportRepository get supportRepository =>
      _supportRepository ??= SupportRepository(apiClient: apiClient);

  /// Allows tests to swap in custom or mock implementations
  static void setMockRepositories({
    AuthRepository? auth,
    GroupRepository? group,
    ExpenseRepository? expense,
    SettlementRepository? settlement,
    FriendRepository? friend,
    ActivityRepository? activity,
    SubscriptionRepository? subscription,
    ProRepository? pro,
    NotificationRepository? notification,
    AdminRepository? admin,
    SupportRepository? support,
    TokenStorage? tokens,
    ApiClient? client,
  }) {
    if (auth != null) _authRepository = auth;
    if (group != null) _groupRepository = group;
    if (expense != null) _expenseRepository = expense;
    if (settlement != null) _settlementRepository = settlement;
    if (friend != null) _friendRepository = friend;
    if (activity != null) _activityRepository = activity;
    if (subscription != null) _subscriptionRepository = subscription;
    if (pro != null) _proRepository = pro;
    if (notification != null) _notificationRepository = notification;
    if (admin != null) _adminRepository = admin;
    if (support != null) _supportRepository = support;
    if (tokens != null) _tokenStorage = tokens;
    if (client != null) _apiClient = client;
    _currencyPreference = CurrencyPreference(tokenStorage: tokenStorage);
    _dataCache?.clear();
    _dataCache = AppDataCache();
    _deepLinkService = DeepLinkService(storage: nonSecretStorage);
  }

  static void reset() {
    _dataCache?.clear();
    _currencyPreference?.clear();
    _nonSecretStorage = null;
    _tokenStorage = null;
    _apiClient = null;
    _currencyPreference = null;
    _dataCache = null;
    _deepLinkService = null;
    _authRepository = null;
    _groupRepository = null;
    _expenseRepository = null;
    _settlementRepository = null;
    _friendRepository = null;
    _activityRepository = null;
    _subscriptionRepository = null;
    _proRepository = null;
    _notificationRepository = null;
    _adminRepository = null;
    _supportRepository = null;
  }
}
