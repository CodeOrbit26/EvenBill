import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/di/injection.dart';
import '../../core/models/entitlement_model.dart';
import '../../core/models/user_model.dart';
import '../../core/providers/auth_provider.dart';
import '../../core/services/avatar_resolver.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/avatars/user_avatar.dart';
import '../../core/widgets/buttons/primary_button.dart';
import '../../core/widgets/dialogs/evenbill_bottom_sheet.dart';
import '../../core/widgets/feedback/app_snackbar.dart';

class EditProfileScreen extends StatefulWidget {
  final UserModel user;
  final EntitlementModel? entitlement;
  final ValueChanged<UserModel>? onProfileUpdated;

  const EditProfileScreen({
    super.key,
    required this.user,
    this.entitlement,
    this.onProfileUpdated,
  });

  @override
  State<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends State<EditProfileScreen> {
  late final TextEditingController _nameController;
  late final TextEditingController _phoneController;
  late final TextEditingController _avatarController;
  late final TextEditingController _emailController;

  final ImagePicker _imagePicker = ImagePicker();
  late UserModel _currentUser;

  String? _nameError;
  String? _phoneError;
  String? _submitError;
  bool _isSaving = false;
  bool _isUploadingPhoto = false;
  bool _isRemovingPhoto = false;

  bool get _isPhotoBusy => _isUploadingPhoto || _isRemovingPhoto;

  @override
  void initState() {
    super.initState();
    _currentUser = widget.user;
    _nameController = TextEditingController(text: widget.user.fullName);
    _phoneController = TextEditingController(
      text: widget.user.phoneNumber ?? '',
    );
    _avatarController = TextEditingController(text: widget.user.avatarUrl ?? '');
    _emailController = TextEditingController(text: widget.user.email);
  }

  String _inferMimeType(String filename) {
    final lower = filename.toLowerCase();
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.webp')) return 'image/webp';
    return 'image/png';
  }

  Future<void> _pickAndUploadPhoto(ImageSource source) async {
    if (_isPhotoBusy || _isSaving) return;
    try {
      final file = await _imagePicker.pickImage(
        source: source,
        imageQuality: 85,
        maxWidth: 1024,
        maxHeight: 1024,
      );
      if (file == null || !mounted) return;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return;

      setState(() => _isUploadingPhoto = true);
      final name = file.name.isNotEmpty ? file.name : 'avatar.jpg';
      final updated = await Injection.authRepository.uploadAvatar(
        bytes: bytes,
        fileName: name,
        mimeType: file.mimeType ?? _inferMimeType(name),
      );
      if (!mounted) return;
      setState(() {
        _currentUser = updated;
        _avatarController.text = updated.avatarUrl ?? '';
        _isUploadingPhoto = false;
      });
      try {
        ProviderScope.containerOf(
          context,
          listen: false,
        ).read(authProvider.notifier).setUser(updated);
      } catch (_) {}
      widget.onProfileUpdated?.call(updated);
      AppSnackbar.showSuccess(context, 'Profile photo uploaded!');
    } catch (e) {
      if (!mounted) return;
      setState(() => _isUploadingPhoto = false);
      AppSnackbar.showError(
        context,
        'Could not upload profile photo: ${e.toString().replaceFirst('Exception: ', '')}',
      );
    }
  }

  Future<void> _removeUploadedPhoto() async {
    if (_isPhotoBusy || _isSaving) return;
    setState(() => _isRemovingPhoto = true);
    try {
      final updated = await Injection.authRepository.removeUploadedAvatar();
      if (!mounted) return;
      setState(() {
        _currentUser = updated;
        _avatarController.text = updated.avatarUrl ?? '';
        _isRemovingPhoto = false;
      });
      try {
        ProviderScope.containerOf(
          context,
          listen: false,
        ).read(authProvider.notifier).setUser(updated);
      } catch (_) {}
      widget.onProfileUpdated?.call(updated);
      AppSnackbar.showSuccess(context, 'Profile photo removed.');
    } catch (e) {
      if (!mounted) return;
      setState(() => _isRemovingPhoto = false);
      AppSnackbar.showError(context, 'Failed to remove photo: $e');
    }
  }

  Future<void> _openPhotoOptionsSheet() async {
    if (_isPhotoBusy || _isSaving) return;
    final hasUploaded = (_currentUser.uploadedAvatarUrl ?? '').trim().isNotEmpty;
    final hasStoredCustom =
        _avatarController.text.trim().isNotEmpty &&
        !AvatarResolver.looksLikeGooglePhotoUrl(_avatarController.text.trim());
    final choice = await showEvenBillOptionsSheet<String>(
      context: context,
      title: 'Profile Photo',
      subtitle: 'Choose a new photo or revert to your default avatar.',
      icon: Icons.account_circle_outlined,
      options: [
        const EvenBillSheetOption(
          value: 'gallery',
          label: 'Choose from Gallery',
          icon: Icons.photo_library_outlined,
        ),
        const EvenBillSheetOption(
          value: 'camera',
          label: 'Take a Photo',
          icon: Icons.photo_camera_outlined,
        ),
        if (hasUploaded)
          const EvenBillSheetOption(
            value: 'remove_uploaded',
            label: 'Remove Uploaded Photo',
            icon: Icons.delete_outline_rounded,
            isDestructive: true,
          )
        else if (hasStoredCustom)
          const EvenBillSheetOption(
            value: 'clear_stored',
            label: 'Remove Photo',
            icon: Icons.delete_outline_rounded,
            isDestructive: true,
          ),
      ],
    );
    if (!mounted) return;
    if (choice == 'gallery') {
      await _pickAndUploadPhoto(ImageSource.gallery);
    } else if (choice == 'camera') {
      await _pickAndUploadPhoto(ImageSource.camera);
    } else if (choice == 'remove_uploaded') {
      await _removeUploadedPhoto();
    } else if (choice == 'clear_stored') {
      setState(() => _avatarController.clear());
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _avatarController.dispose();
    _emailController.dispose();
    super.dispose();
  }

  String? _validatedPreviewAvatarUrl() {
    final raw = _avatarController.text.trim();
    if (raw.isEmpty) return null;
    if (AvatarResolver.looksLikeGooglePhotoUrl(raw) ||
        raw.toLowerCase().startsWith('https://')) {
      final uri = Uri.tryParse(raw);
      if (uri != null && uri.hasAuthority) return raw;
    }
    return null;
  }

  bool _validateFields() {
    final name = _nameController.text.trim();
    final phone = _phoneController.text.trim();

    String? nextNameErr;
    String? nextPhoneErr;

    if (name.isEmpty) {
      nextNameErr = 'Display name cannot be empty.';
    } else if (name.length < 2) {
      nextNameErr = 'Display name must be at least 2 characters.';
    } else if (name.length > 120) {
      nextNameErr = 'Display name must be under 120 characters.';
    }

    if (phone.isNotEmpty) {
      final formatOk = RegExp(r'^\+?[0-9\s\-\(\)]{7,20}$').hasMatch(phone);
      final digitCount = phone.replaceAll(RegExp(r'\D'), '').length;
      if (!formatOk || digitCount < 7 || digitCount > 15) {
        nextPhoneErr =
            'Enter a valid phone number (7–15 digits, optional + code).';
      }
    }

    setState(() {
      _nameError = nextNameErr;
      _phoneError = nextPhoneErr;
      _submitError = null;
    });

    return nextNameErr == null && nextPhoneErr == null;
  }

  Future<void> _saveProfile() async {
    if (_isSaving || _isPhotoBusy) return;
    if (!_validateFields()) return;

    final newName = _nameController.text.trim();
    final newPhone = _phoneController.text.trim();
    final newAvatar = _avatarController.text.trim();

    setState(() {
      _isSaving = true;
      _submitError = null;
    });

    try {
      final updated = await Injection.authRepository
          .updateMe(
            fullName: newName,
            phoneNumber: newPhone,
            avatarUrl: newAvatar,
          )
          .timeout(const Duration(seconds: 20));

      Injection.dataCache.setProfile(updated, entitlement: widget.entitlement);
      if (mounted) {
        try {
          ProviderScope.containerOf(
            context,
            listen: false,
          ).read(authProvider.notifier).setUser(updated);
        } catch (_) {
          // Safe when rendered outside ProviderScope in standalone tests
        }
      }
      widget.onProfileUpdated?.call(updated);

      if (!mounted) return;
      AppSnackbar.showSuccess(context, 'Profile updated successfully!');
      Navigator.of(context).pop(updated);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _submitError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final previewName = _nameController.text.trim().isNotEmpty
        ? _nameController.text.trim()
        : _currentUser.fullName;
    final isGoogleStored = AvatarResolver.looksLikeGooglePhotoUrl(
      _avatarController.text.trim(),
    );
    final typedCustomUrl = isGoogleStored ? null : _validatedPreviewAvatarUrl();
    final previewUser = _currentUser.copyWith(
      fullName: previewName,
      avatarUrl: typedCustomUrl ?? _currentUser.avatarUrl,
      clearAvatarUrl:
          _avatarController.text.trim().isEmpty &&
          _currentUser.googleAvatarUrl == null &&
          _currentUser.uploadedAvatarUrl == null,
    );
    final avatarCandidates = AvatarResolver.resolveCandidates(previewUser);
    final hasGooglePhoto =
        _currentUser.googleAvatarUrl != null || isGoogleStored;
    final activeSourceLabel = hasGooglePhoto && typedCustomUrl == null
        ? 'Synced from Google profile'
        : (_currentUser.uploadedAvatarUrl != null
              ? 'Uploaded EvenBill photo active'
              : (avatarCandidates.isNotEmpty
                    ? 'Custom profile photo active'
                    : 'Showing initials fallback'));
    final isPro = _currentUser.isPro;
    final isSuperAdmin = _currentUser.isSuperAdmin;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          key: const Key('edit_profile_back_button'),
          icon: const Icon(Icons.arrow_back_rounded),
          tooltip: 'Back',
          onPressed: (_isSaving || _isPhotoBusy)
              ? null
              : () => Navigator.of(context).pop(),
        ),
        title: const Text('Edit Profile'),
        actions: [
          TextButton(
            onPressed: (_isSaving || _isPhotoBusy) ? null : _saveProfile,
            child: Text(
              _isSaving ? 'Saving...' : 'Save',
              style: TextStyle(fontWeight: FontWeight.w700, color: accent),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: AppSpacing.screenPadding,
          children: [
            // Profile Photo & Preview Card (tap avatar directly to update)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Semantics(
                      button: true,
                      label: 'Change profile photo',
                      child: InkWell(
                        key: const Key('edit_profile_avatar_tap_target'),
                        onTap: (_isPhotoBusy || _isSaving)
                            ? null
                            : _openPhotoOptionsSheet,
                        customBorder: const CircleBorder(),
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            UserAvatar(
                              name: previewName,
                              imageUrl: avatarCandidates.isNotEmpty
                                  ? avatarCandidates.first
                                  : null,
                              fallbackUrls: avatarCandidates.length > 1
                                  ? avatarCandidates.sublist(1)
                                  : const [],
                              size: 74,
                              showBadge: false,
                            ),
                            if (_isPhotoBusy)
                              Positioned.fill(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.45),
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Center(
                                    child: SizedBox(
                                      width: 22,
                                      height: 22,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2.2,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            Positioned(
                              right: -2,
                              bottom: -2,
                              child: Container(
                                width: 26,
                                height: 26,
                                decoration: BoxDecoration(
                                  color: accent,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: AppColors.cardBg(isDark),
                                    width: 2,
                                  ),
                                ),
                                child: Icon(
                                  Icons.camera_alt_rounded,
                                  size: 13,
                                  color: AppColors.onAccent(isDark),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            previewName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.titleMedium(isDark).copyWith(
                              fontWeight: FontWeight.w800,
                              fontSize: 17,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            activeSourceLabel,
                            style: AppTypography.bodySmall(isDark),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _isUploadingPhoto
                                ? 'Uploading new photo...'
                                : (_isRemovingPhoto
                                      ? 'Removing photo...'
                                      : 'Tap your photo to change or remove'),
                            style: AppTypography.bodySmall(isDark).copyWith(
                              color: accent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.md),

            // Personal Information Section
            Text(
              'Personal Information',
              style: AppTypography.labelLarge(isDark)
                  .copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: AppSpacing.xs),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    TextField(
                      key: const Key('edit_profile_name_field'),
                      controller: _nameController,
                      enabled: !_isSaving,
                      textCapitalization: TextCapitalization.words,
                      onChanged: (_) {
                        setState(() {
                          if (_nameError != null) _nameError = null;
                        });
                      },
                      decoration: InputDecoration(
                        labelText: 'Display Name',
                        hintText: 'Your full name',
                        errorText: _nameError,
                        prefixIcon: const Icon(Icons.person_outline_rounded),
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      key: const Key('edit_profile_phone_field'),
                      controller: _phoneController,
                      enabled: !_isSaving,
                      keyboardType: TextInputType.phone,
                      onChanged: (_) {
                        if (_phoneError != null) {
                          setState(() => _phoneError = null);
                        }
                      },
                      decoration: InputDecoration(
                        labelText: 'Phone Number (Optional)',
                        hintText: '+91 98765 43210',
                        errorText: _phoneError,
                        prefixIcon: const Icon(Icons.phone_outlined),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.md),

            // Account Identity Card (Read-only Email & Verification)
            Text(
              'Account Information',
              style: AppTypography.labelLarge(isDark)
                  .copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: AppSpacing.xs),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      key: const Key('edit_profile_email_field'),
                      controller: _emailController,
                      enabled: false,
                      decoration: const InputDecoration(
                        labelText: 'Account Email (Read-only)',
                        helperText: 'Connected to your authenticated login identity. Email cannot be changed here.',
                        helperMaxLines: 2,
                        prefixIcon: Icon(Icons.lock_outline_rounded),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Icon(
                          widget.user.isVerified
                              ? Icons.verified_rounded
                              : Icons.mark_email_unread_outlined,
                          size: 18,
                          color: widget.user.isVerified
                              ? (isDark
                                    ? AppColors.darkAccent
                                    : AppColors.positive(isDark))
                              : AppColors.warningCol(isDark),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            widget.user.isVerified
                                ? 'Verified Account • Email confirmed with Supabase Auth'
                                : 'Email verification pending',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: widget.user.isVerified
                                  ? (isDark
                                        ? AppColors.darkTextSecondary
                                        : AppColors.positive(isDark))
                                  : AppColors.warningCol(isDark),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.md),

            // Account Membership Card (Server-managed)
            Text(
              'Account Membership',
              style: AppTypography.labelLarge(isDark)
                  .copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: AppSpacing.xs),
            Card(
              child: ListTile(
                leading: Icon(
                  isSuperAdmin
                      ? Icons.admin_panel_settings_rounded
                      : (isPro
                            ? Icons.workspace_premium_rounded
                            : Icons.card_membership_outlined),
                  color: (isSuperAdmin || isPro) ? accent : null,
                ),
                title: Text(
                  isSuperAdmin
                      ? 'Super Admin'
                      : (isPro
                            ? 'EvenBill Pro (${widget.entitlement?.plan ?? 'PRO'})'
                            : 'Free Plan'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  isSuperAdmin
                      ? 'Protected platform administrator account'
                      : (isPro
                            ? 'Server-verified Pro subscription active'
                            : 'Standard group & expense splitting active'),
                  style: const TextStyle(fontSize: 12),
                ),
                trailing: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: isDark
                        ? AppColors.darkElevated
                        : accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(isDark ? 6 : 999),
                    border: isDark
                        ? Border.all(color: AppColors.darkBorder)
                        : null,
                  ),
                  child: Text(
                    isSuperAdmin ? 'ADMIN' : (isPro ? 'PRO' : 'FREE'),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: accent,
                    ),
                  ),
                ),
              ),
            ),

            if (_submitError != null) ...[
              const SizedBox(height: AppSpacing.md),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.negative(isDark).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppColors.negative(isDark).withValues(alpha: 0.3),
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
                          color: AppColors.negative(isDark),
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: AppSpacing.lg),
            PrimaryButton(
              key: const Key('save_profile_button'),
              label: _isSaving ? 'Saving Changes...' : 'Save Changes',
              isLoading: _isSaving,
              onPressed: (_isSaving || _isPhotoBusy) ? null : _saveProfile,
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }
}
