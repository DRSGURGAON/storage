import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../models/notice_model.dart';
import '../repositories/notice_repository.dart';
import '../../../core/utils/number_format.dart';
import '../../../app/theme/brand.dart';

/// Every letter sent about money owed, newest first. This list is the
/// trail: it shows what was asked, when, and how it went out.
class NoticeListScreen extends StatefulWidget {
  const NoticeListScreen({super.key});

  @override
  State<NoticeListScreen> createState() => _NoticeListScreenState();
}

class _NoticeListScreenState extends State<NoticeListScreen> {
  static final _dateFormat = DateFormat('dd MMM yyyy');

  List<NoticeModel> _notices = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
  }

  Future<void> _load() async {
    final notices = await NoticeRepository.instance.getAll();
    if (!mounted) return;
    setState(() {
      _notices = notices;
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
        title: const Text('Notices Sent'),
        centerTitle: true,
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          final noticeId = await context.push('/notice-create');
          await _load();
          if (noticeId is String && context.mounted) {
            await context.push('/notice-pdf', extra: noticeId);
            await _load();
          }
        },
        icon: const Icon(Icons.mail_outline),
        label: const Text('Send a Notice'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _notices.isEmpty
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
                            Icons.mail_outline,
                            size: 32,
                            color: Brand.inkMuted,
                          ),
                        ),
                        const SizedBox(height: 14),
                        const Text(
                          'No notice sent yet.\nWhen rent stays unpaid, send a '
                          'reminder from here - and keep the proof.',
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
                    itemCount: _notices.length,
                    itemBuilder: (context, index) {
                      final notice = _notices[index];
                      final tint = switch (notice.kind) {
                        NoticeKind.reminder => Brand.skyInk,
                        NoticeKind.finalNotice => Brand.amberInk,
                        NoticeKind.disposal => Brand.coralInk,
                      };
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
                              switch (notice.kind) {
                                NoticeKind.reminder => Icons.notifications_outlined,
                                NoticeKind.finalNotice => Icons.warning_amber_outlined,
                                NoticeKind.disposal => Icons.gavel_outlined,
                              },
                              size: 20,
                              color: tint,
                            ),
                          ),
                          title: Text(notice.customerName,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                color: Brand.ink,
                              )),
                          subtitle: Text(
                            '${notice.kind.label}  ·  ${formatRupees(notice.amountDue)}'
                            '\n${_date(notice.noticeDate)}  ·  ${notice.noticeNo}'
                            '${notice.sentVia.isEmpty ? '' : '  ·  ${notice.sentVia}'}',
                            style: const TextStyle(color: Brand.inkMuted),
                          ),
                          isThreeLine: true,
                          trailing: const Icon(Icons.chevron_right, color: Brand.inkMuted),
                          onTap: () async {
                            await context.push('/notice-pdf', extra: notice.id);
                            await _load();
                          },
                        ),
                      );
                    },
                  ),
                ),
    );
  }

  String _date(String iso) {
    final parsed = DateTime.tryParse(iso);
    return parsed == null ? '-' : _dateFormat.format(parsed);
  }
}
