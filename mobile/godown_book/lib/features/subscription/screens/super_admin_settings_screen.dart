import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/subscription/super_admin_scope.dart';
import '../models/subscription_plan_model.dart';
import '../models/subscription_settings_model.dart';
import '../repositories/subscription_plan_repository.dart';
import '../repositories/subscription_settings_repository.dart';
import '../../signature/repositories/signature_repository.dart';
import '../services/platform_settings_service.dart';
import '../utils/payment_screenshot_picker.dart';
import '../../../core/utils/number_format.dart';
import '../../../app/theme/brand.dart';

/// Section 9-10's Super Admin configuration screen - plan pricing, UPI/
/// QR, demo limits, watermark, and expiry-warning schedule. Every write
/// here goes through SubscriptionPlanRepository/
/// SubscriptionSettingsRepository, both of which independently enforce
/// SuperAdminScope on the write side (Section 32) - this screen's own
/// _isSuperAdmin gate is a UX convenience, not the actual security
/// boundary.
class SuperAdminSettingsScreen extends StatefulWidget {
  const SuperAdminSettingsScreen({super.key});

  @override
  State<SuperAdminSettingsScreen> createState() =>
      _SuperAdminSettingsScreenState();
}

class _SuperAdminSettingsScreenState extends State<SuperAdminSettingsScreen> {
  List<SubscriptionPlanModel> _plans = [];
  SubscriptionSettingsModel? _settings;
  bool _loading = true;
  bool _isSuperAdmin = false;

  final _upiIdController = TextEditingController();
  final _merchantNameController = TextEditingController();
  final _paymentInstructionsController = TextEditingController();
  final _demoLimitController = TextEditingController();
  final _teamLimitFreeController = TextEditingController();
  final _teamLimitPaidController = TextEditingController();
  final _watermarkTextController = TextEditingController();
  final _expiryWarningDaysController = TextEditingController();

  String? _qrImagePath;
  String? _qrImagePath2;
  final _qrLabel1Controller = TextEditingController();
  final _qrLabel2Controller = TextEditingController();
  final _signBaseUrlController = TextEditingController();
  final _whatsappController = TextEditingController();
  final _supportPhoneController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _upiIdController.dispose();
    _merchantNameController.dispose();
    _paymentInstructionsController.dispose();
    _demoLimitController.dispose();
    _teamLimitFreeController.dispose();
    _teamLimitPaidController.dispose();
    _watermarkTextController.dispose();
    _expiryWarningDaysController.dispose();
    _qrLabel1Controller.dispose();
    _qrLabel2Controller.dispose();
    _signBaseUrlController.dispose();
    _whatsappController.dispose();
    _supportPhoneController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    await SuperAdminScope.refresh();

    if (!SuperAdminScope.isSuperAdmin) {
      if (!mounted) return;
      setState(() {
        _isSuperAdmin = false;
        _loading = false;
      });
      return;
    }

    final plans = await SubscriptionPlanRepository.instance.getAllPlans();
    // What every company has, not just this phone's last edit.
    await SubscriptionSettingsRepository.instance.syncPublished();
    final settings = await SubscriptionSettingsRepository.instance.get();
    // The signing address lives in the published platform settings,
    // not the local row - it is the same for every company.
    final platform = await PlatformSettingsService.instance.fetch();

    if (!mounted) return;

    setState(() {
      _plans = plans;
      _settings = settings;
      _qrImagePath = settings.qrImagePath;
      _qrImagePath2 = settings.qrImagePath2;
      _qrLabel1Controller.text = settings.qrLabel1 ?? '';
      _qrLabel2Controller.text = settings.qrLabel2 ?? '';
      _upiIdController.text = settings.upiId;
      _merchantNameController.text = settings.merchantName;
      // The published numbers are what every company sees; the local
      // row is only this device's last edit.
      _whatsappController.text = (platform?.whatsappNumber.isNotEmpty ?? false)
          ? platform!.whatsappNumber
          : settings.whatsappNumber;
      _supportPhoneController.text =
          (platform?.supportPhoneNumber.isNotEmpty ?? false)
              ? platform!.supportPhoneNumber
              : settings.supportPhoneNumber;
      _paymentInstructionsController.text = settings.paymentInstructions;
      _demoLimitController.text = '${settings.demoGenerationLimit}';
      _teamLimitFreeController.text = '${settings.teamUserLimitFree}';
      _teamLimitPaidController.text = '${settings.teamUserLimitPaid}';
      _watermarkTextController.text = settings.watermarkText;
      _expiryWarningDaysController.text = settings.expiryWarningDaysCsv;
      // A blank published address means "none chosen", not "links off":
      // show the address actually in use.
      _signBaseUrlController.text =
          (platform?.signBaseUrl.trim().isNotEmpty ?? false)
              ? platform!.signBaseUrl
              : SignatureRepository.signBaseUrl;
      _isSuperAdmin = true;
      _loading = false;
    });
  }

  Future<void> _pickQr({required int slot}) async {
    try {
      final result = await PaymentScreenshotPicker.pickQrImage();
      if (result == null) return;

      setState(() {
        if (slot == 1) {
          _qrImagePath = result.path;
        } else {
          _qrImagePath2 = result.path;
        }
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  /// Reads a locally-picked QR image's bytes for publishing. Null when
  /// no image is set or the file has gone missing.
  Future<Uint8List?> _readBytes(String? path) async {
    if (path == null || path.isEmpty) return null;

    final file = File(path);
    if (!await file.exists()) return null;

    return file.readAsBytes();
  }

  Future<void> _saveSettings() async {
    final settings = _settings;
    if (settings == null) return;

    final demoLimit = int.tryParse(_demoLimitController.text.trim());
    if (demoLimit == null || demoLimit < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a valid demo generation limit.')),
      );
      return;
    }

    final teamLimitFree = int.tryParse(_teamLimitFreeController.text.trim());
    final teamLimitPaid = int.tryParse(_teamLimitPaidController.text.trim());
    if (teamLimitFree == null ||
        teamLimitFree < 1 ||
        teamLimitPaid == null ||
        teamLimitPaid < teamLimitFree) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Enter valid team sizes - at least 1, and the paid limit must '
            'be at least the free one.',
          ),
        ),
      );
      return;
    }

    try {
      await SubscriptionSettingsRepository.instance.save(
        settings.copyWith(
          upiId: _upiIdController.text.trim(),
          merchantName: _merchantNameController.text.trim(),
          whatsappNumber: _whatsappController.text.trim(),
          supportPhoneNumber: _supportPhoneController.text.trim(),
          qrImagePath: _qrImagePath,
          qrLabel1: _qrLabel1Controller.text.trim(),
          qrImagePath2: _qrImagePath2,
          qrLabel2: _qrLabel2Controller.text.trim(),
          paymentInstructions: _paymentInstructionsController.text.trim(),
          demoGenerationLimit: demoLimit,
          watermarkText: _watermarkTextController.text.trim(),
          expiryWarningDaysCsv: _expiryWarningDaysController.text.trim(),
          teamUserLimitFree: teamLimitFree,
          teamUserLimitPaid: teamLimitPaid,
        ),
      );

      // Publish to Firestore so EVERY company's install sees this QR
      // and UPI - saving locally alone would leave the QR on this
      // device only, which is exactly the bug this publish step fixes.
      // A failure here is reported separately from the local save,
      // because the local save genuinely did succeed and re-saving
      // would be the wrong instruction to give.
      try {
        await PlatformSettingsService.instance.publish(
          upiId: _upiIdController.text.trim(),
          merchantName: _merchantNameController.text.trim(),
          whatsappNumber: _whatsappController.text.trim(),
          supportPhoneNumber: _supportPhoneController.text.trim(),
          qr1: await _readBytes(_qrImagePath),
          qr2: await _readBytes(_qrImagePath2),
          qrLabel1: _qrLabel1Controller.text.trim(),
          qrLabel2: _qrLabel2Controller.text.trim(),
          signBaseUrl: _signBaseUrlController.text.trim(),
          paymentInstructions: _paymentInstructionsController.text.trim(),
          demoGenerationLimit: demoLimit,
          watermarkText: _watermarkTextController.text.trim(),
          expiryWarningDaysCsv: _expiryWarningDaysController.text.trim(),
          teamUserLimitFree: teamLimitFree,
          teamUserLimitPaid: teamLimitPaid,
        );
        final signAddress = _signBaseUrlController.text.trim();
        SignatureRepository.signBaseUrl = signAddress.isEmpty
            ? SignatureRepository.defaultSignBaseUrl
            : signAddress;
      } catch (error) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Saved on this device, but could not publish to all '
              'companies: $error',
            ),
            duration: const Duration(seconds: 6),
          ),
        );
        return;
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Settings published to every company. Their app picks them '
            'up the next time it opens.',
          ),
        ),
      );
      _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _editPlanPrice(SubscriptionPlanModel plan) async {
    final priceController = TextEditingController(
      text: plan.price == 0 ? '' : plan.price.toStringAsFixed(0),
    );
    final discountController = TextEditingController(
      text: plan.discountAmount == 0 ? '' : plan.discountAmount.toStringAsFixed(0),
    );
    final taxController = TextEditingController(
      text: plan.taxPercent == 0 ? '' : plan.taxPercent.toStringAsFixed(0),
    );

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('${plan.name} - Pricing'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              textInputAction: TextInputAction.next,
              controller: priceController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Price (₹)'),
            ),
            TextField(
              textInputAction: TextInputAction.next,
              controller: discountController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Discount (₹)'),
            ),
            TextField(
              textInputAction: TextInputAction.next,
              controller: taxController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Tax (%)'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      await SubscriptionPlanRepository.instance.updatePlan(
        plan.copyWith(
          price: double.tryParse(priceController.text.trim()) ?? plan.price,
          discountAmount:
              double.tryParse(discountController.text.trim()) ?? 0,
          taxPercent: double.tryParse(taxController.text.trim()) ?? 0,
        ),
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Price published to every company.')),
      );
      _load();
    } catch (e) {
      if (!mounted) return;
      _reportPlanFailure(e);
    }
  }

  Future<void> _setRecommended(SubscriptionPlanModel plan) async {
    try {
      await SubscriptionPlanRepository.instance.setRecommended(plan.id);
      if (!mounted) return;
      _load();
    } catch (e) {
      if (!mounted) return;
      _reportPlanFailure(e);
    }
  }

  /// A plan edit writes the local row first and publishes second, so a
  /// failure here almost always means the publish - the price IS
  /// changed on this device and asking for it again would be wrong.
  /// The list is reloaded either way so the screen shows what the
  /// device actually holds.
  void _reportPlanFailure(Object error) {
    final denied = error is SuperAdminRequiredException;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          denied
              ? 'Only a Super Admin can change plan prices.'
              : 'Saved on this device, but could not publish to every '
                  'company: $error',
        ),
        duration: const Duration(seconds: 6),
      ),
    );
    if (!denied) _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.canPop()
              ? context.pop()
              : context.go('/super-admin'),
        ),
        title: const Text('Plans & Settings'),
        centerTitle: true,
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : !_isSuperAdmin
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'This area requires Super Admin access.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
                  children: [
                    Text('Plans', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 4),
                    Text(
                      'A price saved here is published to every company - '
                      'their app picks it up the next time it opens the '
                      'subscription screen.',
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: Brand.inkMuted),
                    ),
                    const SizedBox(height: 8),
                    for (final plan in _plans)
                      Card(
                        child: ListTile(
                          title: Text(plan.name),
                          subtitle: Text(
                            '${formatRupees(plan.finalAmount)} • '
                            '${plan.durationMonths} months'
                            '${plan.isRecommended ? ' • Recommended' : ''}',
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (!plan.isRecommended)
                                IconButton(
                                  icon: const Icon(Icons.star_border),
                                  tooltip: 'Mark Recommended',
                                  onPressed: () => _setRecommended(plan),
                                ),
                              IconButton(
                                icon: const Icon(Icons.edit_outlined),
                                onPressed: () => _editPlanPrice(plan),
                              ),
                            ],
                          ),
                        ),
                      ),

                    const SizedBox(height: 24),

                    Text('Payment Settings', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    TextField(
                      textInputAction: TextInputAction.next,
                      controller: _upiIdController,
                      decoration: const InputDecoration(labelText: 'UPI ID'),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      textInputAction: TextInputAction.next,
                      controller: _merchantNameController,
                      decoration: const InputDecoration(labelText: 'Merchant Name'),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      textInputAction: TextInputAction.next,
                      controller: _whatsappController,
                      keyboardType: TextInputType.phone,
                      decoration: const InputDecoration(
                        labelText: 'Support WhatsApp Number',
                        hintText: 'Where customers send the payment screenshot',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      textInputAction: TextInputAction.next,
                      controller: _supportPhoneController,
                      keyboardType: TextInputType.phone,
                      decoration: const InputDecoration(
                        labelText: 'Support Phone Number',
                        hintText: 'The number the Call Support buttons dial',
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Both QR codes are shown together to the user, who '
                      'picks whichever one they want to pay to. Labels '
                      '(e.g. "SBI", "HDFC Bank") help the user tell them '
                      'apart - optional, but recommended.',
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: Brand.inkMuted),
                    ),
                    const SizedBox(height: 12),

                    TextField(
                      textInputAction: TextInputAction.next,
                      controller: _qrLabel1Controller,
                      decoration: const InputDecoration(
                        labelText: 'QR 1 Label (optional)',
                        hintText: 'e.g. SBI',
                      ),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: () => _pickQr(slot: 1),
                      icon: Icon(
                        _qrImagePath != null
                            ? Icons.check_circle
                            : Icons.qr_code,
                      ),
                      label: Text(
                        _qrImagePath != null ? 'QR 1 Uploaded' : 'Upload QR 1',
                      ),
                    ),
                    if (_qrImagePath != null) ...[
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.file(
                          File(_qrImagePath!),
                          width: 150,
                          height: 150,
                          fit: BoxFit.contain,
                        ),
                      ),
                    ],

                    const SizedBox(height: 20),

                    TextField(
                      textInputAction: TextInputAction.next,
                      controller: _qrLabel2Controller,
                      decoration: const InputDecoration(
                        labelText: 'QR 2 Label (optional)',
                        hintText: 'e.g. HDFC Bank',
                      ),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: () => _pickQr(slot: 2),
                      icon: Icon(
                        _qrImagePath2 != null
                            ? Icons.check_circle
                            : Icons.qr_code,
                      ),
                      label: Text(
                        _qrImagePath2 != null ? 'QR 2 Uploaded' : 'Upload QR 2',
                      ),
                    ),
                    if (_qrImagePath2 != null) ...[
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.file(
                          File(_qrImagePath2!),
                          width: 150,
                          height: 150,
                          fit: BoxFit.contain,
                        ),
                      ),
                    ],

                    const SizedBox(height: 12),
                    TextField(
                      controller: _paymentInstructionsController,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'Payment Instructions',
                      ),
                    ),

                    const SizedBox(height: 24),

                    Text('Customer Signing',
                        style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    TextField(
                      textInputAction: TextInputAction.next,
                      controller: _signBaseUrlController,
                      keyboardType: TextInputType.url,
                      decoration: const InputDecoration(
                        labelText: 'Signing page web address',
                        hintText: 'https://storagebill-pro.web.app/sign',
                        helperText: 'Where the signature link opens. Leave '
                            'it as it is unless the signing page is hosted '
                            'somewhere else.',
                        helperMaxLines: 3,
                      ),
                    ),

                    const SizedBox(height: 24),

                    Text('Limited Mode', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    TextField(
                      textInputAction: TextInputAction.next,
                      controller: _demoLimitController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Demo Generations Per Document Type',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      textInputAction: TextInputAction.next,
                      controller: _watermarkTextController,
                      decoration: const InputDecoration(
                        labelText: 'Watermark Text',
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            textInputAction: TextInputAction.next,
                            controller: _teamLimitFreeController,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'Team Size - Free',
                              helperText: 'Owner included',
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextField(
                            textInputAction: TextInputAction.next,
                            controller: _teamLimitPaidController,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'Team Size - Paid',
                              helperText: 'Owner included',
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      textInputAction: TextInputAction.next,
                      controller: _expiryWarningDaysController,
                      decoration: const InputDecoration(
                        labelText: 'Expiry Warning Days (comma-separated)',
                        hintText: '30,15,7,3,1',
                      ),
                    ),

                    const SizedBox(height: 24),

                    SizedBox(
                      height: 52,
                      child: ElevatedButton(
                        onPressed: _saveSettings,
                        child: const Text('Save Settings'),
                      ),
                    ),
                  ],
                ),
    );
  }
}
