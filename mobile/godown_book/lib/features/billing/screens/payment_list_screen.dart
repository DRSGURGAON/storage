import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../shared/widgets/confirm_delete_dialog.dart';
import '../../../shared/widgets/document_actions_sheet.dart';
import '../models/payment_model.dart';
import '../providers/billing_provider.dart';
import '../repositories/billing_repository.dart';
import '../../../core/utils/number_format.dart';
import '../../../core/contact/whatsapp_templates.dart';
import '../../../shared/widgets/load_error_view.dart';
import '../../../app/theme/brand.dart';

class PaymentListScreen extends ConsumerStatefulWidget {
  const PaymentListScreen({super.key});

  @override
  ConsumerState<PaymentListScreen> createState() => _PaymentListScreenState();
}

class _PaymentListScreenState extends ConsumerState<PaymentListScreen> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final payments = ref.watch(paymentListProvider);
    final query = _search.text.trim().toLowerCase();

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.canPop() ? context.pop() : context.go('/dashboard'),
        ),
        title: const Text('Payment Receipts'),
        centerTitle: true,
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          final paymentId = await context.push('/payment-create');
          ref.invalidate(paymentListProvider);
          ref.invalidate(billListProvider);
          if (paymentId is String && context.mounted) {
            await context.push('/receipt-pdf', extra: paymentId);
            ref.invalidate(paymentListProvider);
          }
        },
        icon: const Icon(Icons.add),
        label: const Text('Receive Payment'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: TextField(
              textInputAction: TextInputAction.search,
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: 'Search customer, phone or receipt no',
                prefixIcon: const Icon(Icons.search),
                isDense: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ),
          Expanded(
            child: payments.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, s) => LoadErrorView(
                message: 'Could not load the receipts.',
                onRetry: () => ref.invalidate(paymentListProvider),
              ),
              data: (all) {
                final list = all.where((p) {
                  if (query.isEmpty) return true;
                  return p.payerName.toLowerCase().contains(query) ||
                      p.payerPhone.contains(query) ||
                      p.receiptNo.toLowerCase().contains(query);
                }).toList();

                if (list.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 72,
                            height: 72,
                            decoration: const BoxDecoration(
                              color: Brand.chip,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.payments_outlined,
                              size: 32,
                              color: Brand.inkMuted,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            all.isEmpty
                                ? 'No payments yet.\nTap Receive Payment when money comes in.'
                                : 'Nothing matches.',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Brand.inkMuted),
                          ),
                        ],
                      ),
                    ),
                  );
                }

                return RefreshIndicator(
                  onRefresh: () async => ref.invalidate(paymentListProvider),
                  child: ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 96),
                    itemCount: list.length,
                    itemBuilder: (context, index) {
                      final payment = list[index];
                      final tint = payment.isCreditNote
                          ? const Color(0xffB35C00)
                          : Brand.mintInk;
                      return Card(
                        margin: const EdgeInsets.symmetric(vertical: 6),
                        child: ListTile(
                          leading: Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: tint.withValues(alpha: 0.13),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(
                              payment.isCreditNote
                                  ? Icons.remove_circle_outline
                                  : Icons.payments_outlined,
                              size: 20,
                              color: tint,
                            ),
                          ),
                          title: Text(
                            payment.receiptNo.isEmpty ? 'Receipt' : payment.receiptNo,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              color: Brand.ink,
                            ),
                          ),
                          subtitle: Text(
                            '${payment.payerName}  •  '
                            '${payment.isCreditNote ? 'Credit note' : payment.mode.label}'
                            '${payment.against.isEmpty ? '' : '  •  ${payment.against}'}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Brand.inkMuted),
                          ),
                          trailing: Text(
                            '${payment.isCreditNote ? '- ' : ''}'
                            '${formatRupees(payment.amount)}',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              color: tint,
                            ),
                          ),
                          onTap: () => _showActions(payment),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showActions(PaymentModel payment) {
    void refresh() {
      ref.invalidate(paymentListProvider);
      ref.invalidate(billListProvider);
    }

    return DocumentActionsSheet.show(
      context,
      title: payment.receiptNo,
      subtitle: '${payment.payerName}  •  ${formatRupees(payment.amount)}',
      customerPhone: payment.payerPhone,
      whatsAppMessage: WhatsAppTemplates.instance.document(
        name: payment.payerName,
        document: payment.isCreditNote ? 'Credit Note' : 'Payment Receipt',
        number: payment.receiptNo,
        amount: payment.amount,
      ),
      actions: [
        DocumentAction(
          icon: Icons.picture_as_pdf_outlined,
          label: 'View / Share PDF',
          color: Theme.of(context).colorScheme.tertiary,
          onTap: () async {
            await context.push('/receipt-pdf', extra: payment.id);
            refresh();
          },
        ),
        DocumentAction(
          icon: Icons.delete_outline,
          label: payment.isCreditNote ? 'Delete Credit Note' : 'Delete Receipt',
          isDestructive: true,
          onTap: () async {
            if (!await confirmDelete(
              context,
              what: payment.isCreditNote ? 'credit note' : 'receipt',
              warning: payment.isCreditNote
                  ? 'The credit note will be deleted and the amount put back '
                      'on the bill.'
                  : 'The receipt will be deleted and the money taken off the '
                      'bill it settled.',
            )) {
              return;
            }
            await BillingRepository.instance.deletePayment(payment.id);
            refresh();
          },
        ),
      ],
    );
  }
}
