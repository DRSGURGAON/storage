import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../../core/tenant/tenant_scope.dart';
import '../../company/models/company_model.dart';
import '../models/subscription_model.dart';
import '../models/subscription_plan_model.dart';
import '../repositories/payment_transaction_repository.dart';
import '../utils/payment_screenshot_picker.dart';

/// Closes the loop that _paymentCard (subscription_screen.dart) only
/// starts: after paying via UPI, the customer tells the app so, with
/// the plan they paid for, the UTR and a screenshot - this is what
/// actually creates the PaymentTransactionModel row the Super Admin's
/// Payment Verification Queue (and its counter) depend on. Sending the
/// WhatsApp screenshot remains available alongside this as a manual
/// fallback; this sheet is the in-app path.
class SubmitPaymentSheet extends StatefulWidget {
  const SubmitPaymentSheet._({
    required this.subscription,
    required this.plans,
    required this.company,
  });

  final SubscriptionModel subscription;
  final List<SubscriptionPlanModel> plans;
  final CompanyModel? company;

  /// Returns true when a payment was submitted.
  static Future<bool> show(
    BuildContext context, {
    required SubscriptionModel subscription,
    required List<SubscriptionPlanModel> plans,
    required CompanyModel? company,
  }) async {
    final submitted = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => SubmitPaymentSheet._(
        subscription: subscription,
        plans: plans,
        company: company,
      ),
    );
    return submitted ?? false;
  }

  @override
  State<SubmitPaymentSheet> createState() => _SubmitPaymentSheetState();
}

class _SubmitPaymentSheetState extends State<SubmitPaymentSheet> {
  final _formKey = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _utr = TextEditingController();
  final _payerName = TextEditingController();
  final _remark = TextEditingController();

  SubscriptionPlanModel? _plan;
  String? _screenshotPath;
  String? _screenshotName;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.plans.isNotEmpty) {
      _plan = widget.plans.firstWhere(
        (p) => p.isRecommended,
        orElse: () => widget.plans.first,
      );
      _amount.text = _plan!.finalAmount.toStringAsFixed(0);
    }
    _payerName.text = widget.company?.companyName.trim() ?? '';
  }

  @override
  void dispose() {
    _amount.dispose();
    _utr.dispose();
    _payerName.dispose();
    _remark.dispose();
    super.dispose();
  }

  Future<void> _pickScreenshot() async {
    setState(() => _error = null);
    try {
      final picked = await PaymentScreenshotPicker.pick();
      if (picked == null || !mounted) return;
      setState(() {
        _screenshotPath = picked.path;
        _screenshotName = picked.name;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  String get _ownMobile {
    final digits = (FirebaseAuth.instance.currentUser?.phoneNumber ?? '')
        .replaceAll(RegExp(r'[^0-9]'), '');
    return digits.length >= 10 ? digits.substring(digits.length - 10) : '';
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    if (_screenshotPath == null) {
      setState(() => _error = 'Please attach the payment screenshot.');
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      await PaymentTransactionRepository.instance.submitPayment(
        companyId: TenantScope.companyId,
        subscriptionId: widget.subscription.id,
        planId: _plan?.id ?? '',
        amount: double.tryParse(_amount.text.trim()) ?? 0,
        utrNumber: _utr.text.trim(),
        payerName: _payerName.text.trim(),
        paymentDate: DateTime.now().toIso8601String(),
        screenshotFilePath: _screenshotPath!,
        screenshotFileName: _screenshotName ?? '',
        remark: _remark.text.trim(),
        companyName: widget.company?.companyName.trim() ?? '',
        ownerMobile: _ownMobile,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = e is StateError ? e.message : '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: DraggableScrollableSheet(
        initialChildSize: 0.88,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        expand: false,
        builder: (context, scrollController) {
          return Form(
            key: _formKey,
            child: ListView(
              controller: scrollController,
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 16),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.outlineVariant,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
                Row(
                  children: [
                    Icon(Icons.verified_outlined,
                        color: Theme.of(context).colorScheme.primary),
                    const SizedBox(width: 8),
                    Text(
                      'Submit Payment for Verification',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                const Text(
                  'Tell us about the payment you just made - Super Admin '
                  'verifies it and activates your subscription.',
                  style: TextStyle(fontSize: 12.5, color: Colors.grey),
                ),
                const SizedBox(height: 18),
                if (widget.plans.isNotEmpty) ...[
                  DropdownButtonFormField<SubscriptionPlanModel>(
                    initialValue: _plan,
                    decoration: const InputDecoration(
                      labelText: 'Plan you paid for',
                      border: OutlineInputBorder(),
                    ),
                    items: widget.plans
                        .map((p) => DropdownMenuItem(
                              value: p,
                              child: Text(
                                '${p.name} - ₹${p.finalAmount.toStringAsFixed(0)}',
                              ),
                            ))
                        .toList(),
                    onChanged: _submitting
                        ? null
                        : (p) => setState(() {
                              _plan = p;
                              if (p != null) {
                                _amount.text = p.finalAmount.toStringAsFixed(0);
                              }
                            }),
                  ),
                  const SizedBox(height: 14),
                ],
                TextFormField(
                  controller: _amount,
                  enabled: !_submitting,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Amount Paid (₹)',
                    border: OutlineInputBorder(),
                    prefixText: '₹ ',
                  ),
                  validator: (v) {
                    final value = double.tryParse((v ?? '').trim());
                    if (value == null || value <= 0) return 'Enter a valid amount';
                    return null;
                  },
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _utr,
                  enabled: !_submitting,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: 'UTR / Transaction Reference Number',
                    hintText: 'As shown in your UPI app',
                    border: OutlineInputBorder(),
                  ),
                  validator: (v) =>
                      (v ?? '').trim().isEmpty ? 'UTR number is required' : null,
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _payerName,
                  enabled: !_submitting,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Paid By (name)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _remark,
                  enabled: !_submitting,
                  decoration: const InputDecoration(
                    labelText: 'Remark (optional)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                InkWell(
                  onTap: _submitting ? null : _pickScreenshot,
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: _screenshotPath != null
                            ? Theme.of(context).colorScheme.primary
                            : Colors.grey.shade400,
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        if (_screenshotPath != null) ...[
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.file(
                              File(_screenshotPath!),
                              width: 44,
                              height: 44,
                              fit: BoxFit.cover,
                            ),
                          ),
                          const SizedBox(width: 12),
                        ] else ...[
                          const Icon(Icons.add_photo_alternate_outlined),
                          const SizedBox(width: 12),
                        ],
                        Expanded(
                          child: Text(
                            _screenshotPath != null
                                ? (_screenshotName ?? 'Screenshot attached')
                                : 'Attach payment screenshot',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Icon(
                          _screenshotPath != null
                              ? Icons.check_circle
                              : Icons.chevron_right,
                          color: _screenshotPath != null ? Colors.green : null,
                        ),
                      ],
                    ),
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(_error!, style: const TextStyle(color: Colors.red)),
                ],
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: _submitting ? null : _submit,
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                  icon: _submitting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.send_outlined, size: 18),
                  label: const Text('Submit for Verification'),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
