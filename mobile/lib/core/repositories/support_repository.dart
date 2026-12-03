import 'dart:convert';

import 'package:dio/dio.dart';

import '../constants/api_constants.dart';
import '../models/support_report_model.dart';
import '../network/api_client.dart';

class SupportAttachmentDraft {
  final String fileName;
  final String mimeType;
  final List<int> bytes;

  const SupportAttachmentDraft({
    required this.fileName,
    required this.mimeType,
    required this.bytes,
  });
}

class SupportRepository {
  final ApiClient apiClient;

  SupportRepository({required this.apiClient});

  Future<SupportReportModel> submitReport({
    required String category,
    required String title,
    required String description,
    String? reproductionSteps,
    String? expectedBehavior,
    String? actualBehavior,
    String? appVersion,
    String? platform,
    String? deviceOsVersion,
    Map<String, dynamic>? diagnostics,
    List<SupportAttachmentDraft> attachments = const <SupportAttachmentDraft>[],
    void Function(int sent, int total)? onSendProgress,
  }) async {
    final fields = <String, dynamic>{
      'category': category.trim(),
      'title': title.trim(),
      'description': description.trim(),
    };
    if (reproductionSteps != null && reproductionSteps.trim().isNotEmpty) {
      fields['reproduction_steps'] = reproductionSteps.trim();
    }
    if (expectedBehavior != null && expectedBehavior.trim().isNotEmpty) {
      fields['expected_behavior'] = expectedBehavior.trim();
    }
    if (actualBehavior != null && actualBehavior.trim().isNotEmpty) {
      fields['actual_behavior'] = actualBehavior.trim();
    }
    if (appVersion != null && appVersion.trim().isNotEmpty) {
      fields['app_version'] = appVersion.trim();
    }
    if (platform != null && platform.trim().isNotEmpty) {
      fields['platform'] = platform.trim();
    }
    if (deviceOsVersion != null && deviceOsVersion.trim().isNotEmpty) {
      fields['device_os_version'] = deviceOsVersion.trim();
    }
    if (diagnostics != null && diagnostics.isNotEmpty) {
      fields['diagnostics_json'] = jsonEncode(diagnostics);
    }

    final formData = FormData.fromMap(fields);
    for (final file in attachments) {
      formData.files.add(
        MapEntry(
          'screenshots',
          MultipartFile.fromBytes(
            file.bytes,
            filename: file.fileName,
            contentType: DioMediaType.parse(file.mimeType),
          ),
        ),
      );
    }

    final res = await apiClient.postMultipart(
      ApiConstants.supportReports,
      formData: formData,
      onSendProgress: onSendProgress,
    );
    return SupportReportModel.fromJson(res as Map<String, dynamic>);
  }

  Future<List<SupportReportModel>> listReports({
    int limit = 20,
    int offset = 0,
  }) async {
    final res = await apiClient.get(
      ApiConstants.supportReports,
      queryParameters: {'limit': limit, 'offset': offset},
    );
    final map = res as Map<String, dynamic>? ?? const <String, dynamic>{};
    final items = map['items'] as List<dynamic>? ?? const [];
    return items
        .whereType<Map<String, dynamic>>()
        .map(SupportReportModel.fromJson)
        .toList();
  }

  Future<SupportReportModel> getReport(String reportId) async {
    final res = await apiClient.get(ApiConstants.supportReportDetail(reportId));
    return SupportReportModel.fromJson(res as Map<String, dynamic>);
  }

  Future<Map<String, String>?> authHeadersForUrl(String url) async {
    final token = await apiClient.tokenStorage.getAccessToken();
    if (token == null || token.isEmpty) return null;
    final apiUri = Uri.tryParse(ApiConstants.baseUrl);
    final urlUri = Uri.tryParse(url);
    if (apiUri != null &&
        urlUri != null &&
        apiUri.host == urlUri.host &&
        urlUri.path.contains('/api/v1/support/')) {
      return {'Authorization': 'Bearer $token'};
    }
    return null;
  }
}
