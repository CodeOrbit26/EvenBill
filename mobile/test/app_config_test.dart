import 'package:flutter_test/flutter_test.dart';
import 'package:evenbill/core/config/app_config.dart';
import 'package:evenbill/core/constants/api_constants.dart';

void main() {
  group('AppConfig Production & Environment Resolution', () {
    test(
      'defaults to live Render production API with no silent local fallback',
      () {
        final url = AppConfig.apiBaseUrl;
        expect(AppConfig.isProduction, isTrue);
        expect(AppConfig.environmentName, 'production');
        expect(url, AppConfig.productionApiBaseUrl);
        expect(url, 'https://evenbill-api.onrender.com/api/v1');
        expect(ApiConstants.baseUrl, url);
        expect(url.contains('localhost'), isFalse);
        expect(url.contains('127.0.0.1'), isFalse);
        expect(url.contains('10.0.2.2'), isFalse);
      },
    );

    test('release/profile builds strictly ignore development flag and reject local URLs', () {
      expect(
        AppConfig.resolveApiBaseUrlForTesting(
          isReleaseOrProfile: true,
          env: AppEnvironment.development,
          isAndroid: true,
        ),
        AppConfig.productionApiBaseUrl,
      );

      for (final localUrl in [
        'http://localhost:8000/api/v1',
        'http://127.0.0.1:8000/api/v1',
        'http://10.0.2.2:8000/api/v1',
        'http://evenbill-api.onrender.com/api/v1', // cleartext HTTP rejected in release
      ]) {
        expect(
          AppConfig.resolveApiBaseUrlForTesting(
            isReleaseOrProfile: true,
            env: AppEnvironment.production,
            definedApiBaseUrl: localUrl,
          ),
          AppConfig.productionApiBaseUrl,
        );
      }
    });

    test(
      'explicit development environment remains available in debug mode',
      () {
        expect(
          AppConfig.resolveApiBaseUrlForTesting(
            isReleaseOrProfile: false,
            env: AppEnvironment.development,
            isAndroid: true,
          ),
          'http://10.0.2.2:8000/api/v1',
        );
        expect(
          AppConfig.resolveApiBaseUrlForTesting(
            isReleaseOrProfile: false,
            env: AppEnvironment.development,
            isWeb: true,
          ),
          'http://localhost:8000/api/v1',
        );
        expect(
          AppConfig.resolveApiBaseUrlForTesting(
            isReleaseOrProfile: false,
            env: AppEnvironment.development,
          ),
          'http://127.0.0.1:8000/api/v1',
        );
      },
    );
  });
}
