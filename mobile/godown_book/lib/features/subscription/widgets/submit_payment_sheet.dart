import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../../app/theme/brand.dart';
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

  InputDecoration _decoration(String label, {String? hint, String? prefix}) {
    const radius = BorderRadius.all(Radius.circular(12));
    return InputDecoration(
      labelText: label,
      hintText: hint,
      prefixText: prefix,
      filled: true,
      fillColor: Brand.paper,
      labelStyle: const TextStyle(color: Brand.inkMuted),
      border: const OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: Brand.line),
      ),
      enabledBorder: const OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: Brand.line),
      ),
      focusedBorder: const OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: Brand.navy, width: 1.5),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        child: Container(
          color: Brand.card,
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
                        margin: const EdgeInsets.only(bottom: 18),
                        decoration: BoxDecoration(
                          color: Brand.line,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                    Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: Brand.mintSoft,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(
                            Icons.verified_outlined,
                            color: Brand.mintInk,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Submit Payment',
                                style: TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w800,
                                  color: Brand.ink,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'For Verification',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Brand.inkMuted,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Brand.skySoft,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Text(
                        'Tell us about the payment you just made - Super '
                        'Admin verifies it and activates your subscription.',
                        style: TextStyle(fontSize: 12.5, color: Brand.skyInk),
                      ),
                    ),
                    const SizedBox(height: 20),
                    if (widget.plans.isNotEmpty) ...[
                      DropdownButtonFormField<SubscriptionPlanModel>(
                        initialValue: _plan,
                        decoration: _decoration('Plan you paid for'),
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
                                    _amount.text =
                                        p.finalAmount.toStringAsFixed(0);
                                  }
                                }),
                      ),
                      const SizedBox(height: 14),
                    ],
                    TextFormField(
                      controller: _amount,
                      enabled: !_submitting,
                      keyboardType: TextInputType.number,
                      decoration: _decoration('Amount Paid', prefix: '₹ '),
                      validator: (v) {
                        final value = double.tryParse((v ?? '').trim());
                        if (value == null || value <= 0) {
                          return 'Enter a valid amount';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _utr,
                      enabled: !_submitting,
                      textCapitalization: TextCapitalization.characters,
                      decoration: _decoration(
                        'UTR / Transaction Reference Number',
                        hint: 'As shown in your UPI app',
                      ),
                      validator: (v) => (v ?? '').trim().isEmpty
                          ? 'UTR number is required'
                          : null,
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _payerName,
                      enabled: !_submitting,
                      textCapitalization: TextCapitalization.words,
                      decoration: _decoration('Paid By (name)'),
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _remark,
                      enabled: !_submitting,
                      decoration: _decoration('Remark (optional)'),
                    ),
                    const SizedBox(height: 18),
                    InkWell(
                      onTap: _submitting ? null : _pickScreenshot,
                      borderRadius: BorderRadius.circular(12),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: _screenshotPath != null
                              ? Brand.mintSoft
                              : Brand.paper,
                          border: Border.all(
                            color: _screenshotPath != null
                                ? Brand.mintInk
                                : Brand.line,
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
                              const Icon(
                                Icons.add_photo_alternate_outlined,
                                color: Brand.inkMuted,
                              ),
                              const SizedBox(width: 12),
                            ],
                            Expanded(
                              child: Text(
                                _screenshotPath != null
                                    ? (_screenshotName ?? 'Screenshot attached')
                                    : 'Attach payment screenshot',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: _screenshotPath != null
                                      ? Brand.mintInk
                                      : Brand.ink,
                                  fontWeight: _screenshotPath != null
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                ),
                              ),
                            ),
                            Icon(
                              _screenshotPath != null
                                  ? Icons.check_circle
                                  : Icons.chevron_right,
                              color: _screenshotPath != null
                                  ? Brand.mintInk
                                  : Brand.inkMuted,
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Brand.coralSoft,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          _error!,
                          style: const TextStyle(
                            color: Brand.coralInk,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 22),
                    FilledButton.icon(
                      onPressed: _submitting ? null : _submit,
                      style: FilledButton.styleFrom(
                        backgroundColor: Brand.navy,
                        foregroundColor: Colors.white,
                        minimumSize: const Size.fromHeight(50),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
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
                      label: const Text(
                        'Submit for Verification',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
