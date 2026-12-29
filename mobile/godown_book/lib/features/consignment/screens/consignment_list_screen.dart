import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../models/consignment_model.dart';
import '../repositories/consignment_repository.dart';
import '../../../core/utils/number_format.dart';
import '../../../app/theme/brand.dart';

/// Every bilty, newest first - who sent it, where it went, and whether
/// it has reached.
class ConsignmentListScreen extends StatefulWidget {
  const ConsignmentListScreen({super.key});

  @override
  State<ConsignmentListScreen> createState() => _ConsignmentListScreenState();
}

class _ConsignmentListScreenState extends State<ConsignmentListScreen> {
  static final _dateFormat = DateFormat('dd MMM yyyy');

  List<ConsignmentModel> _consignments = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
  }

  Future<void> _load() async {
    final consignments = await ConsignmentRepository.instance.getAll();
    if (!mounted) return;
    setState(() {
      _consignments = consignments;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () =>
              context.canPop() ? context.pop() : context.go('/dashboard'),
        ),
        title: const Text('Bilty / Lorry Receipts'),
        centerTitle: true,
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          final id = await context.push('/bilty-create');
          await _load();
          if (id is String && context.mounted) {
            await context.push('/bilty-pdf', extra: id);
            await _load();
          }
        },
        icon: const Icon(Icons.fire_truck_outlined),
        label: const Text('New Bilty'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _consignments.isEmpty
              ? Center(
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
                            Icons.fire_truck_outlined,
                            size: 32,
                            color: Brand.inkMuted,
                          ),
                        ),
                        const SizedBox(height: 14),
                        const Text(
                          'No bilty yet.\nWhen goods move by truck, make a bilty '
                          '- it is the paper every claim and every checkpost '
                          'asks for.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Brand.inkMuted),
                        ),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 90),
                    itemCount: _consignments.length,
                    itemBuilder: (context, index) {
                      final c = _consignments[index];
                      final tint = c.isDelivered ? Brand.mintInk : Brand.skyInk;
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
                              c.isDelivered
                                  ? Icons.check_circle_outline
                                  : Icons.local_shipping_outlined,
                              size: 20,
                              color: tint,
                            ),
                          ),
                          title: Text(
                            c.consignorName,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              color: Brand.ink,
                            ),
                          ),
                          subtitle: Text(
                            '${c.lrNo}  ·  ${_dateFormat.format(DateTime.tryParse(c.lrDate) ?? DateTime.now())}'
                            '\n${c.fromPlace.isEmpty ? '-' : c.fromPlace} → '
                            '${c.toPlace.isEmpty ? '-' : c.toPlace}'
                            '  ·  ${c.totalPackages} pkg  ·  ${c.status.label}',
                            style: const TextStyle(color: Brand.inkMuted),
                          ),
                          isThreeLine: true,
                          trailing: c.freightBalance > 0.004 && !c.isDelivered
                              ? Text('${formatRupees(c.freightBalance)}\nto pay',
                                  textAlign: TextAlign.right,
                                  style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: Brand.coralInk))
                              : const Icon(Icons.chevron_right, color: Brand.inkMuted),
                          onTap: () async {
                            await context.push('/bilty-pdf', extra: c.id);
                            await _load();
                          },
                        ),
                      );
                    },
                  ),
                ),
    );
  }
}
