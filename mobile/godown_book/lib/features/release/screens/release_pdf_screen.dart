import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/contact/whatsapp_templates.dart';
import '../../../core/subscription/document_type.dart';
import '../../../shared/widgets/company_not_configured.dart';
import '../../../shared/widgets/document_pdf_view.dart';
import '../../../shared/widgets/pdf_document_actions.dart';
import '../../billing/services/storage_charge_calculator.dart';
import '../../company/controllers/company_controller.dart';
import '../../company/models/company_model.dart';
import '../../signature/models/signature_request_model.dart';
import '../../signature/repositories/signature_repository.dart';
import '../../signature/screens/signature_request_screen.dart';
import '../../storage_booking/repositories/storage_booking_repository.dart';
import '../models/goods_release_model.dart';
import '../repositories/goods_release_repository.dart';
import '../services/release_pdf_service.dart';
import '../../../app/theme/brand.dart';

class ReleasePdfScreen extends StatefulWidget {
  final String releaseId;

  const ReleasePdfScreen({super.key, required this.releaseId});

  @override
  State<ReleasePdfScreen> createState() => _ReleasePdfScreenState();
}

class _ReleasePdfScreenState extends State<ReleasePdfScreen> {
  static final _dateFormat = DateFormat('dd-MM-yyyy');

  Uint8List? _menuPdfBytes;
  GoodsReleaseModel? _release;
  CompanyModel? _company;
  SignedSignature? _signature;
  bool _loading = true;
  int _version = 0;

  /// Whether the booking this release came from still has rent to
  /// bill - the storage detail screen's own "Make Final Bill" tile
  /// isn't reachable from here otherwise, and this is where an
  /// operator naturally lands right after releasing the goods.
  bool _canMakeBill = false;

  final Set<String> _selectedCopies = {...ReleasePdfService.copyLabels};

  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
  }

  Future<void> _load() async {
    final release = await GoodsReleaseRepository.instance.getById(widget.releaseId);
    final company = await CompanyController.instance.getCompany();
    final signature = await SignatureRepository.instance
        .signedFor(DocumentType.releaseRecord, widget.releaseId);

    var canMakeBill = false;
    if (release != null && release.bookingId.isNotEmpty) {
      final booking =
          await StorageBookingRepository.instance.getById(release.bookingId);
      canMakeBill =
          booking != null && StorageChargeCalculator.hasUnbilledRent(booking);
    }

    if (!mounted) return;
    setState(() {
      _release = release;
      _company = company;
      _signature = signature;
      _canMakeBill = canMakeBill;
      _loading = false;
    });
  }

  String get _fileName =>
      'Release-${(_release?.releaseNo ?? '').replaceAll('/', '-')}.pdf';

  @override
  Widget build(BuildContext context) {
    final release = _release;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.canPop() ? context.pop() : context.go('/releases'),
        ),
        title: const Text('Release Record'),
        centerTitle: true,
        actions: [
          PdfActionsMenu(
            documentLabel: 'Release',
            fileName: () => _fileName,
            getPdfBytes: () => _menuPdfBytes,
            customerPhone: release?.customerPhone,
            onEdit: release == null
                ? null
                : () async {
                    await context.push('/release-edit', extra: widget.releaseId);
                    _version++;
                    await _load();
                  },
            onDelete: () => GoodsReleaseRepository.instance.delete(widget.releaseId),
            afterDelete: () =>
                context.canPop() ? context.pop() : context.go('/releases'),
            deleteWarning: 'The record will be deleted and the goods put back '
                'on the storage record.',
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : release == null
              ? const Center(child: Text('Release not found.'))
              : (_company == null || !_company!.isConfigured)
                  ? CompanyNotConfigured(
                      missing: _company?.missingFields ?? const ['Company details'])
                  : Column(
                      children: [
                        _copySelector(),
                        Expanded(
                          child: DocumentPdfView(
                            documentType: DocumentType.releaseRecord,
                            fileName: _fileName,
                            rebuildKey:
                                '${_selectedCopies.join('|')}|${_signature?.signedAt ?? ''}|$_version',
                            onBytes: (bytes) => _menuPdfBytes = bytes,
                            whatsAppPhone: release.customerPhone,
                            shareMessage: WhatsAppTemplates.instance.document(
                              name: release.customerName,
                              document: 'Release Record',
                              number: release.releaseNo,
                            ),
                            build: ({required showWatermark}) =>
                                ReleasePdfService.instance.build(
                              release,
                              _company,
                              showWatermark: showWatermark,
                              customerSignature: _signature?.image,
                              customerSignatureNote: _signatureNote,
                              copies: _selectedCopies.toList(),
                            ),
                          ),
                        ),
                        _signatureBar(release),
                        if (_canMakeBill) _nextDocumentsPanel(release),
                      ],
                    ),
    );
  }

  /// The next thing an operator does after releasing goods, right here
  /// below the record - not tucked into the app bar - the same way
  /// Bill N Bilty shows what follows a booking.
  Widget _nextDocumentsPanel(GoodsReleaseModel release) {
    return Container(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Card(
        margin: EdgeInsets.zero,
        child: ListTile(
          leading: const Icon(Icons.receipt_long_outlined),
          title: const Text('Storage Bill'),
          subtitle: const Text('Rent on this record is still to be billed'),
          trailing: FilledButton(
            onPressed: () async {
              await context.push('/bill-create', extra: release.bookingId);
              _version++;
              await _load();
            },
            child: const Text('Make Bill'),
          ),
        ),
      ),
    );
  }

  String get _signatureNote {
    final signature = _signature;
    if (signature == null) return '';
    final signedAt = DateTime.tryParse(signature.signedAt);
    final on = signedAt == null ? '' : ' on ${_dateFormat.format(signedAt)}';
    final by = signature.signerName.trim().isEmpty
        ? ''
        : ' by ${signature.signerName.trim()}';
    return 'Signed electronically$on$by';
  }

  /// The customer's own signature on the release is what answers "I
  /// never got my goods back" months later, so the app asks for it on
  /// the same screen the paper is printed from.
  Widget _signatureBar(GoodsReleaseModel release) {
    final signed = _signature != null;

    return SafeArea(
      top: false,
      child: Container(
        width: double.infinity,
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
        child: Row(
          children: [
            Icon(signed ? Icons.verified_outlined : Icons.draw_outlined,
                size: 20, color: signed ? Brand.mintInk : null),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                signed
                    ? 'Customer signature taken${_signatureNote.isEmpty ? '' : ' - ${_signatureNote.toLowerCase()}'}'
                    : 'No customer signature on this release yet',
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
            TextButton(
              onPressed: () => _openSignature(release),
              child: Text(signed ? 'Manage' : 'Take signature'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openSignature(GoodsReleaseModel release) async {
    await context.push(
      '/signature',
      extra: SignatureRequestArgs(
        documentType: DocumentType.releaseRecord,
        documentId: release.id,
        documentNo: release.releaseNo,
        customerName: release.collectedByName.trim().isEmpty
            ? release.customerName
            : release.collectedByName,
        customerPhone: release.collectedByPhone.trim().isEmpty
            ? release.customerPhone
            : release.collectedByPhone,
        title: 'Goods Release',
        details: [
          SignatureDetail('Release No.', release.releaseNo),
          SignatureDetail('Against Receipt', release.bookingNo),
          SignatureDetail(
            'Goods',
            release.items
                // The PDF prints 2.5, so what the customer signs for
                // must not read 3.
                .map((i) => '${i.itemName} - ${_qty(i.quantity)} ${i.unit}')
                .join(', '),
          ),
          SignatureDetail('Collected by', release.collectedByName),
          if (release.vehicleNumber.trim().isNotEmpty)
            SignatureDetail('Vehicle', release.vehicleNumber),
        ],
        terms: 'I have received the goods listed above in good order and '
            'condition.\nI confirm I am the customer, or authorised by the '
            'customer to collect these goods.',
      ),
    );
    await _load();
  }

  Widget _copySelector() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Row(
        children: [
          const Text('Copies', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
          const SizedBox(width: 10),
          for (final label in ReleasePdfService.copyLabels)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilterChip(
                label: Text(label.replaceAll(' COPY', ''),
                    style: const TextStyle(fontSize: 11)),
                selected: _selectedCopies.contains(label),
                onSelected: (on) {
                  setState(() {
                    if (on) {
                      _selectedCopies.add(label);
                    } else if (_selectedCopies.length > 1) {
                      _selectedCopies.remove(label);
                    }
                  });
                },
              ),
            ),
        ],
      ),
    );
  }
}

/// Same rule as PdfPageKit.qty: whole numbers print plain, fractions
/// keep their decimals.
String _qty(double v) =>
    v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();
