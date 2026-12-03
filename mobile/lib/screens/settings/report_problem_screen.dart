import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/di/injection.dart';
import '../../core/models/support_report_model.dart';
import '../../core/network/api_client.dart';
import '../../core/repositories/support_repository.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/dialogs/evenbill_bottom_sheet.dart';

class ReportProblemScreen extends StatefulWidget {
  final String? initialCategory;
  final SupportRepository? supportRepositoryOverride;
  final Future<List<SupportAttachmentDraft>> Function()? pickImagesOverride;

  const ReportProblemScreen({
    super.key,
    this.initialCategory,
    this.supportRepositoryOverride,
    this.pickImagesOverride,
  });

  @override
  State<ReportProblemScreen> createState() => _ReportProblemScreenState();
}

class _ReportProblemScreenState extends State<ReportProblemScreen> {
  static const int _maxAttachments = 5;
  static const int _maxAttachmentBytes = 5 * 1024 * 1024;

  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _descriptionController = TextEditingController();
  final TextEditingController _stepsController = TextEditingController();
  final TextEditingController _expectedController = TextEditingController();
  final TextEditingController _actualController = TextEditingController();
  final ImagePicker _imagePicker = ImagePicker();

  late String _category;
  bool _includeDiagnostics = true;
  bool _showOptionalContext = false;
  bool _isSubmitting = false;
  double _uploadProgress = 0.0;
  String? _titleError;
  String? _descriptionError;
  String? _attachmentError;
  String? _submitError;
  final List<SupportAttachmentDraft> _attachments = <SupportAttachmentDraft>[];
  SupportReportModel? _submittedReport;

  SupportRepository get _repo =>
      widget.supportRepositoryOverride ?? Injection.supportRepository;

  @override
  void initState() {
    super.initState();
    _category = widget.initialCategory ?? 'ui_display';
  }

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    _stepsController.dispose();
    _expectedController.dispose();
    _actualController.dispose();
    super.dispose();
  }

  String _inferMimeFromFilename(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.webp')) return 'image/webp';
    return 'image/png';
  }

  Future<void> _pickScreenshots() async {
    if (_isSubmitting) return;
    if (_attachments.length >= _maxAttachments) {
      setState(() {
        _attachmentError =
            'Maximum $_maxAttachments screenshots allowed per report.';
      });
      return;
    }

    setState(() => _attachmentError = null);

    try {
      final List<SupportAttachmentDraft> pickedDrafts;
      if (widget.pickImagesOverride != null) {
        pickedDrafts = await widget.pickImagesOverride!();
      } else {
        final files = await _imagePicker.pickMultiImage(
          imageQuality: 85,
          maxWidth: 1600,
          maxHeight: 1600,
        );
        if (files.isEmpty) return;
        pickedDrafts = <SupportAttachmentDraft>[];
        for (final xFile in files) {
          final bytes = await xFile.readAsBytes();
          final name = xFile.name.isNotEmpty ? xFile.name : 'screenshot.jpg';
          pickedDrafts.add(
            SupportAttachmentDraft(
              fileName: name,
              mimeType: xFile.mimeType ?? _inferMimeFromFilename(name),
              bytes: bytes,
            ),
          );
        }
      }

      if (!mounted || pickedDrafts.isEmpty) return;

      final rejected = <String>[];
      final accepted = <SupportAttachmentDraft>[];
      final remainingSlots = _maxAttachments - _attachments.length;

      for (final draft in pickedDrafts) {
        final mime = draft.mimeType.toLowerCase();
        if (mime != 'image/png' &&
            mime != 'image/jpeg' &&
            mime != 'image/jpg' &&
            mime != 'image/webp') {
          rejected.add('${draft.fileName} (unsupported format)');
          continue;
        }
        if (draft.bytes.isEmpty) {
          rejected.add('${draft.fileName} (empty file)');
          continue;
        }
        if (draft.bytes.length > _maxAttachmentBytes) {
          rejected.add('${draft.fileName} (over 5 MB)');
          continue;
        }
        if (accepted.length >= remainingSlots) {
          rejected.add('${draft.fileName} (limit $_maxAttachments reached)');
          continue;
        }
        accepted.add(draft);
      }

      setState(() {
        _attachments.addAll(accepted);
        if (rejected.isNotEmpty) {
          _attachmentError = 'Skipped: ${rejected.join(', ')}';
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _attachmentError = 'Could not access photo gallery: $e';
        });
      }
    }
  }

  String _platformName() {
    if (kIsWeb) return 'web';
    try {
      if (Platform.isAndroid) return 'android';
      if (Platform.isIOS) return 'ios';
      return Platform.operatingSystem;
    } catch (_) {
      return 'unknown';
    }
  }

  String _deviceOsVersion() {
    if (kIsWeb) return 'Web Browser';
    try {
      return Platform.operatingSystemVersion.split('\n').first.trim();
    } catch (_) {
      return 'Unknown';
    }
  }

  Map<String, dynamic>? _buildDiagnostics(BuildContext context) {
    if (!_includeDiagnostics) return null;
    final brightness = Theme.of(context).brightness;
    return <String, dynamic>{
      'platform': _platformName(),
      'theme_mode': brightness == Brightness.dark ? 'dark' : 'light',
      'locale': Localizations.localeOf(context).toLanguageTag(),
      'push_status':
          Injection.dataCache.cachedNotificationPreferences?.pushEnabled == true
          ? 'enabled'
          : 'disabled_or_unknown',
    };
  }

  bool _validateForm() {
    final title = _titleController.text.trim();
    final desc = _descriptionController.text.trim();
    String? titleErr;
    String? descErr;

    if (title.length < 4) {
      titleErr = 'Enter a concise title (at least 4 characters).';
    } else if (title.length > 200) {
      titleErr = 'Title must stay under 200 characters.';
    }

    if (desc.length < 10) {
      descErr = 'Describe what happened in at least 10 characters.';
    } else if (desc.length > 4000) {
      descErr = 'Description exceeds maximum length of 4000 characters.';
    }

    setState(() {
      _titleError = titleErr;
      _descriptionError = descErr;
      _submitError = null;
    });
    return titleErr == null && descErr == null;
  }

  Future<void> _submit() async {
    if (_isSubmitting || !_validateForm()) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _isSubmitting = true;
      _uploadProgress = 0.0;
      _submitError = null;
    });

    try {
      final created = await _repo.submitReport(
        category: _category,
        title: _titleController.text,
        description: _descriptionController.text,
        reproductionSteps: _stepsController.text,
        expectedBehavior: _expectedController.text,
        actualBehavior: _actualController.text,
        appVersion: '1.0.0',
        platform: _platformName(),
        deviceOsVersion: _deviceOsVersion(),
        diagnostics: _buildDiagnostics(context),
        attachments: _attachments,
        onSendProgress: (sent, total) {
          if (!mounted || total <= 0) return;
          setState(() {
            _uploadProgress = (sent / total).clamp(0.0, 1.0);
          });
        },
      );

      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _submittedReport = created;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _submitError = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _submitError = 'Failed to submit report. Please retry ($e).';
      });
    }
  }

  Future<void> _openCategoryPicker() async {
    if (_isSubmitting) return;
    final picked = await showEvenBillOptionsSheet<String>(
      context: context,
      title: 'Issue Category',
      subtitle: 'Choose the closest area affected by this issue.',
      icon: Icons.category_outlined,
      selectedValue: _category,
      options: SupportCategoryOption.options
          .map(
            (opt) =>
                EvenBillSheetOption<String>(value: opt.id, label: opt.label),
          )
          .toList(),
    );
    if (picked != null && mounted) {
      setState(() => _category = picked);
    }
  }

  Future<void> _openPastReportsSheet() async {
    await showEvenBillBottomSheet<void>(
      context: context,
      builder: (ctx) => _PastReportsSheetBody(repository: _repo),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Report a Problem'),
        actions: [
          TextButton.icon(
            key: const Key('report_past_reports_btn'),
            onPressed: _isSubmitting ? null : _openPastReportsSheet,
            icon: const Icon(Icons.history_rounded, size: 18),
            label: const Text('History'),
          ),
        ],
      ),
      body: SafeArea(
        child: _submittedReport != null
            ? _buildConfirmationView(context, isDark, accent, _submittedReport!)
            : _buildFormView(context, isDark, accent),
      ),
    );
  }

  Widget _buildConfirmationView(
    BuildContext context,
    bool isDark,
    Color accent,
    SupportReportModel report,
  ) {
    return ListView(
      padding: AppSpacing.screenPadding,
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Align(
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppColors.positive(isDark).withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.check_circle_rounded,
                      color: AppColors.positive(isDark),
                      size: 38,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Problem Report Submitted',
                  textAlign: TextAlign.center,
                  style: AppTypography.titleLarge(isDark)
                      .copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 6),
                Text(
                  'Your report and attached screenshots have been securely received.',
                  textAlign: TextAlign.center,
                  style: AppTypography.bodyMedium(isDark),
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.accentSubtle(isDark),
                    borderRadius: AppRadius.roundedMd,
                  ),
                  child: Column(
                    children: [
                      Text(
                        'Reference ID',
                        style: AppTypography.labelSmall(isDark),
                      ),
                      const SizedBox(height: 4),
                      SelectableText(
                        report.referenceCode,
                        key: const Key('report_reference_code'),
                        style: AppTypography.titleLarge(
                          isDark,
                        ).copyWith(color: accent, fontWeight: FontWeight.w800),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                _MetaSummaryRow(
                  label: 'Category',
                  value: SupportCategoryOption.labelFor(report.category),
                ),
                _MetaSummaryRow(label: 'Title', value: report.title),
                _MetaSummaryRow(
                  label: 'Screenshots',
                  value: '${report.attachments.length} attached',
                ),
                _MetaSummaryRow(label: 'Status', value: report.status),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _openPastReportsSheet,
                        child: const Text('View History'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: () => Navigator.of(context).pop(report),
                        child: const Text('Done'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildFormView(BuildContext context, bool isDark, Color accent) {
    return ListView(
      padding: AppSpacing.screenPadding,
      children: [
        Card(
          child: ListTile(
            key: const Key('report_category_selector'),
            leading: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppColors.accentSubtle(isDark),
                borderRadius: AppRadius.roundedSm,
              ),
              child: Icon(Icons.bug_report_outlined, color: accent, size: 20),
            ),
            title: const Text(
              'Issue Category',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              SupportCategoryOption.labelFor(_category),
              style: AppTypography.bodyLarge(isDark)
                  .copyWith(fontWeight: FontWeight.w700),
            ),
            trailing: const Icon(Icons.keyboard_arrow_down_rounded),
            onTap: _openCategoryPicker,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const Key('report_title_field'),
                  controller: _titleController,
                  enabled: !_isSubmitting,
                  maxLength: 200,
                  onChanged: (_) {
                    if (_titleError != null) setState(() => _titleError = null);
                  },
                  decoration: InputDecoration(
                    labelText: 'Short Summary *',
                    hintText: 'e.g. Group balance didn\'t refresh after settle',
                    errorText: _titleError,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                TextField(
                  key: const Key('report_description_field'),
                  controller: _descriptionController,
                  enabled: !_isSubmitting,
                  minLines: 4,
                  maxLines: 7,
                  maxLength: 4000,
                  onChanged: (_) {
                    if (_descriptionError != null) {
                      setState(() => _descriptionError = null);
                    }
                  },
                  decoration: InputDecoration(
                    labelText: 'What Happened? *',
                    hintText: 'Explain the issue clearly, including the screen you were on.',
                    alignLabelWithHint: true,
                    errorText: _descriptionError,
                  ),
                ),
                Theme(
                  data: Theme.of(context)
                      .copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    initiallyExpanded: _showOptionalContext,
                    onExpansionChanged: (v) =>
                        setState(() => _showOptionalContext = v),
                    title: Text(
                      'Steps & Expected Behavior (Optional)',
                      style: AppTypography.bodyMedium(isDark)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                    children: [
                      const SizedBox(height: 6),
                      TextField(
                        controller: _stepsController,
                        enabled: !_isSubmitting,
                        minLines: 2,
                        maxLines: 4,
                        decoration: const InputDecoration(
                          labelText: 'Steps to Reproduce',
                          hintText: '1. Open Overview\n2. Tap Group...',
                          alignLabelWithHint: true,
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _expectedController,
                        enabled: !_isSubmitting,
                        maxLines: 3,
                        decoration: const InputDecoration(
                          labelText: 'Expected Behavior',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _actualController,
                        enabled: !_isSubmitting,
                        maxLines: 3,
                        decoration: const InputDecoration(
                          labelText: 'Actual Behavior',
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),

        // Screenshots Upload Section
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Screenshots',
                      style: AppTypography.titleMedium(isDark)
                          .copyWith(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      '${_attachments.length}/$_maxAttachments (max 5 MB each)',
                      style: AppTypography.bodySmall(isDark),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (_attachments.isNotEmpty) ...[
                  SizedBox(
                    height: 112,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: _attachments.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 10),
                      itemBuilder: (_, idx) {
                        final item = _attachments[idx];
                        final sizeKb = (item.bytes.length / 1024).ceil().clamp(
                          1,
                          9999,
                        );
                        return Stack(
                          children: [
                            Container(
                              width: 96,
                              decoration: BoxDecoration(
                                borderRadius: AppRadius.roundedMd,
                                border: Border.all(
                                  color: AppColors.borderCol(isDark),
                                ),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Expanded(
                                    child: Image.memory(
                                      Uint8List.fromList(item.bytes),
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, _, _) => Center(
                                        child: Icon(
                                          Icons.broken_image_outlined,
                                          color: AppColors.textMutedCol(isDark),
                                        ),
                                      ),
                                    ),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 3,
                                    ),
                                    color: AppColors.elevatedBg(isDark),
                                    child: Text(
                                      '$sizeKb KB',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Positioned(
                              top: 4,
                              right: 4,
                              child: GestureDetector(
                                onTap: _isSubmitting
                                    ? null
                                    : () => setState(
                                        () => _attachments.removeAt(idx),
                                      ),
                                child: Container(
                                  width: 24,
                                  height: 24,
                                  decoration: const BoxDecoration(
                                    color: Colors.black87,
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(
                                    Icons.close_rounded,
                                    size: 14,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                OutlinedButton.icon(
                  key: const Key('report_add_screenshots_btn'),
                  onPressed: _isSubmitting ? null : _pickScreenshots,
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: Text(
                    _attachments.isEmpty
                        ? 'Attach Screenshots from Gallery'
                        : 'Add More Screenshots',
                  ),
                ),
                if (_attachmentError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _attachmentError!,
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.negative(isDark),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),

        // Non-sensitive diagnostics switch
        Card(
          child: SwitchListTile(
            secondary: Icon(Icons.devices_other_rounded, color: accent),
            title: const Text(
              'Include Device Diagnostics',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
            subtitle: const Text(
              'App version, OS platform, locale & theme mode only — never tokens or balances.',
              style: TextStyle(fontSize: 12),
            ),
            value: _includeDiagnostics,
            onChanged: _isSubmitting
                ? null
                : (v) => setState(() => _includeDiagnostics = v),
          ),
        ),

        if (_isSubmitting) ...[
          const SizedBox(height: AppSpacing.sm),
          LinearProgressIndicator(
            value: _uploadProgress > 0 && _uploadProgress < 1
                ? _uploadProgress
                : null,
          ),
          const SizedBox(height: 6),
          Text(
            _attachments.isNotEmpty
                ? 'Uploading screenshots & submitting report...'
                : 'Submitting report...',
            textAlign: TextAlign.center,
            style: AppTypography.bodySmall(isDark),
          ),
        ],

        if (_submitError != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.negative(isDark).withValues(alpha: 0.1),
              borderRadius: AppRadius.roundedMd,
              border: Border.all(
                color: AppColors.negative(isDark).withValues(alpha: 0.35),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.error_outline_rounded,
                  color: AppColors.negative(isDark),
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _submitError!,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: AppColors.negative(isDark),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],

        const SizedBox(height: AppSpacing.md),
        SizedBox(
          height: 50,
          child: ElevatedButton.icon(
            key: const Key('report_submit_btn'),
            onPressed: _isSubmitting ? null : _submit,
            icon: const Icon(Icons.send_rounded, size: 18),
            label: Text(
              _isSubmitting ? 'Submitting...' : 'Submit Problem Report',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ),
        const SizedBox(height: 24),
      ],
    );
  }
}

class _MetaSummaryRow extends StatelessWidget {
  final String label;
  final String value;

  const _MetaSummaryRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Text(label, style: AppTypography.bodySmall(isDark)),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}

class _PastReportsSheetBody extends StatefulWidget {
  final SupportRepository repository;

  const _PastReportsSheetBody({required this.repository});

  @override
  State<_PastReportsSheetBody> createState() => _PastReportsSheetBodyState();
}

class _PastReportsSheetBodyState extends State<_PastReportsSheetBody> {
  bool _loading = true;
  String? _error;
  List<SupportReportModel> _reports = const <SupportReportModel>[];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.repository.listReports();
      if (mounted) {
        setState(() {
          _reports = list;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Unable to load reports ($e).';
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const EvenBillBottomSheetHeader(
          icon: Icons.support_agent_rounded,
          title: 'Submitted Reports',
          subtitle: 'Track reference IDs and responses for your reports.',
        ),
        const SizedBox(height: 12),
        if (_loading)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Column(
              children: [
                Text(_error!, style: AppTypography.bodyMedium(isDark)),
                const SizedBox(height: 10),
                OutlinedButton(onPressed: _load, child: const Text('Retry')),
              ],
            ),
          )
        else if (_reports.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
              'No problem reports submitted yet.',
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium(isDark),
            ),
          )
        else
          for (final report in _reports)
            Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          report.referenceCode,
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 12.5,
                            color: AppColors.accent(isDark),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.accentSubtle(isDark),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            report.status,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: AppColors.accent(isDark),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      report.title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      SupportCategoryOption.labelFor(report.category),
                      style: AppTypography.bodySmall(isDark),
                    ),
                    if (report.attachments.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      SizedBox(
                        height: 68,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: report.attachments.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (_, idx) {
                            final att = report.attachments[idx];
                            final url = att.resolvedSignedUrl;
                            if (url == null) return const SizedBox.shrink();
                            return FutureBuilder<Map<String, String>?>(
                              future: widget.repository.authHeadersForUrl(url),
                              builder: (_, snap) => ClipRRect(
                                borderRadius: AppRadius.roundedSm,
                                child: Image.network(
                                  url,
                                  headers: snap.data,
                                  width: 68,
                                  height: 68,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, _, _) => Container(
                                    width: 68,
                                    height: 68,
                                    color: AppColors.elevatedBg(isDark),
                                    child: const Icon(
                                      Icons.broken_image_outlined,
                                      size: 20,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
      ],
    );
  }
}
