import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/utils/id_generator.dart';
import '../../../shared/widgets/charge_line_row.dart';
import '../../../shared/widgets/customer_name_field.dart';
import '../../../shared/widgets/gst_fields.dart';
import '../../../shared/widgets/save_problem.dart';
import '../../company/controllers/company_controller.dart';
import '../../master/repositories/charge_head_repository.dart';
import '../../storage_booking/models/storage_booking_model.dart';
import '../../storage_booking/repositories/storage_booking_repository.dart';
import '../../voice_entry/models/voice_bill_draft.dart';
import '../../voice_entry/models/voice_reading.dart';
import '../../voice_entry/services/voice_bill_parser.dart';
import '../../voice_entry/widgets/voice_entry_sheet.dart';
import '../../voice_entry/widgets/voice_fill.dart';
import '../models/bill_model.dart';
import '../repositories/billing_repository.dart';
import '../services/storage_charge_calculator.dart';
import '../../../app/theme/brand.dart';

/// Raise or edit a storage bill. Opened from a storage record it fills
/// itself in: the period picks up where the last bill stopped and the
/// storage charge is worked out from the agreed rate.
class BillFormScreen extends StatefulWidget {
  final String? editBillId;

  /// Storage record to bill, when started from one.
  final String? bookingId;

  const BillFormScreen({super.key, this.editBillId, this.bookingId});

  @override
  State<BillFormScreen> createState() => _BillFormScreenState();
}

class _BillFormScreenState extends State<BillFormScreen> with VoiceFill {
  static final _dateFormat = DateFormat('dd MMM yyyy');

  BillModel? _draft;
  StorageBookingModel? _booking;
  List<StorageBookingModel> _openBookings = const [];
  bool _loading = true;
  bool _saving = false;

  final _customerName = TextEditingController();
  final _customerPhone = TextEditingController();
  final _customerGst = TextEditingController();
  final _discount = TextEditingController();
  final _gstPercent = TextEditingController();
  GstSplit _gstSplit = GstSplit.auto;
  final _notes = TextEditingController();

  String _customerId = '';
  String _customerAddress = '';
  String _customerCity = '';
  String _customerState = '';
  String _customerPincode = '';
  DateTime _billDate = DateTime.now();
  DateTime? _periodFrom;
  DateTime? _periodTo;
  DateTime? _dueDate;
  final List<BillLineModel> _lines = [];
  final _amounts = LineAmountControllers();
  String? _focusLineId;

  /// Whether the company has a GSTIN - a supplier without one cannot
  /// collect GST, so BillingRepository.saveBill drops the typed rate
  /// at save time regardless of what is on screen. Starts true so the
  /// preview matches the common case while this loads, and is
  /// corrected the moment the company profile comes back.
  bool _gstRegistered = true;

  bool get _isEdit => widget.editBillId != null;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      await _loadOrThrow();
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      showSaveProblem(context, error);
    }
  }

  Future<void> _loadOrThrow() async {
    _openBookings = await StorageBookingRepository.instance.getOpen();

    final company = await CompanyController.instance.getCompany();
    _gstRegistered =
        company == null || company.gstNumber.trim().isNotEmpty;

    if (_isEdit) {
      final bill = await BillingRepository.instance.getBillById(widget.editBillId!);
      if (bill != null) {
        _draft = bill;
        if (bill.bookingId.isNotEmpty) {
          _booking = await StorageBookingRepository.instance.getById(bill.bookingId);
        }
        _apply(bill);
        if (mounted) setState(() => _loading = false);
        return;
      }
    }

    if (widget.bookingId != null) {
      final booking = await StorageBookingRepository.instance.getById(widget.bookingId!);
      if (booking != null) {
        _booking = booking;
        final draft = await BillingRepository.instance.draftForBooking(booking);
        _draft = draft;
        _apply(draft);
        if (mounted) setState(() => _loading = false);
        return;
      }
    }

    _draft = BillModel(
      id: IdGenerator.generateId(),
      billDate: DateTime.now().toIso8601String(),
      customerName: '',
      createdAt: '',
    );
    _dueDate = DateTime.now().add(const Duration(days: 7));
    if (mounted) setState(() => _loading = false);
  }

  void _apply(BillModel bill) {
    _customerId = bill.customerId;
    _customerName.text = bill.customerName;
    _customerPhone.text = bill.customerPhone;
    _customerGst.text = bill.customerGst;
    _customerAddress = bill.customerAddress;
    _customerCity = bill.customerCity;
    _customerState = bill.customerState;
    _customerPincode = bill.customerPincode;
    _discount.text = bill.discountValue == 0 ? '' : _num(bill.discountValue);
    _gstPercent.text = bill.gstPercent == 0 ? '' : _num(bill.gstPercent);
    _gstSplit = GstSplit.fromAmounts(cgst: bill.cgstAmount, igst: bill.igstAmount);
    _notes.text = bill.notes;
    _billDate = DateTime.tryParse(bill.billDate) ?? DateTime.now();
    _periodFrom = DateTime.tryParse(bill.periodFrom);
    _periodTo = DateTime.tryParse(bill.periodTo);
    _dueDate = DateTime.tryParse(bill.dueDate);
    _lines
      ..clear()
      ..addAll(bill.lines);
  }

  static String _num(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  /// Never DateTime.parse on a stored string: one unreadable date must
  /// not stop the storage picker from opening.
  String _billedUptoLabel(String raw) {
    final date = DateTime.tryParse(raw);
    if (date == null) return '';
    return '  •  billed to ${_dateFormat.format(date)}';
  }

  @override
  void dispose() {
    for (final c in [_customerName, _customerPhone, _customerGst, _discount, _gstPercent, _notes]) {
      c.dispose();
    }
    _amounts.dispose();
    super.dispose();
  }

  void _amountTyped(int i, String text) {
    final value = double.tryParse(text.trim()) ?? 0;
    setState(() {
      _lines[i] = _lines[i].copyWith(quantity: 1, rate: value, amount: value);
    });
  }

  /// One tap on a charge head adds its row with the cursor in the box.
  /// The storage charge is never added this way - it is worked out
  /// from the record and the period.
  Future<void> _addFromHeads() async {
    final heads = await ChargeHeadRepository.instance.getAll();
    if (!mounted) return;
    final present = _lines.map((l) => l.chargeName.toLowerCase()).toSet();
    final missing = heads
        .where((h) =>
            h.chargeName != 'Storage Rent' &&
            !present.contains(h.chargeName.toLowerCase()))
        .toList();

    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Text('Add a charge',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ),
            for (final head in missing)
              ListTile(
                title: Text(head.chargeName),
                onTap: () => Navigator.pop(sheetContext, head.chargeName),
              ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Something else...'),
              onTap: () => Navigator.pop(sheetContext, ''),
            ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    if (picked.isEmpty) {
      await _addCharge();
      return;
    }

    final head = missing.firstWhere((h) => h.chargeName == picked);
    final line = BillLineModel(
      id: IdGenerator.generateId(),
      chargeName: head.chargeName,
      quantity: 1,
      rate: head.defaultAmount,
      amount: head.defaultAmount,
      taxable: head.taxable,
    );
    setState(() {
      _lines.add(line);
      _focusLineId = line.id;
    });
  }

  /// Quantity, rate, description and GST for one line - the things a
  /// row does not have room for.
  Future<void> _editLine(int index) async {
    final line = _lines[index];
    final name = TextEditingController(text: line.chargeName);
    final description = TextEditingController(text: line.description);
    final quantity = TextEditingController(text: _num(line.quantity));
    final rate = TextEditingController(text: line.rate == 0 ? '' : _num(line.rate));
    var taxable = line.taxable;

    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Charge details'),
          content: SingleChildScrollView(
            // Room for the first field's floating label, which the
            // scroll view would otherwise clip.
            padding: const EdgeInsets.only(top: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: name,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(labelText: 'Charge *'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: description,
                  textCapitalization: TextCapitalization.sentences,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(labelText: 'Details'),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: quantity,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        textInputAction: TextInputAction.next,
                        decoration: const InputDecoration(labelText: 'Qty'),
                        onChanged: (_) => setDialogState(() {}),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: rate,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        textInputAction: TextInputAction.done,
                        decoration: const InputDecoration(labelText: 'Rate (₹)'),
                        onChanged: (_) => setDialogState(() {}),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Amount: ₹${((double.tryParse(quantity.text) ?? 1) * (double.tryParse(rate.text) ?? 0)).toStringAsFixed(2)}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: taxable,
                  title: const Text('GST applies'),
                  onChanged: (v) => setDialogState(() => taxable = v ?? true),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                if (name.text.trim().isEmpty) return;
                Navigator.pop(dialogContext, true);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (saved != true) return;

    final qty = double.tryParse(quantity.text.trim()) ?? 1;
    final rateValue = double.tryParse(rate.text.trim()) ?? 0;
    final updated = line.copyWith(
      chargeName: name.text.trim(),
      description: description.text.trim(),
      quantity: qty <= 0 ? 1 : qty,
      rate: rateValue,
      amount: (qty <= 0 ? 1 : qty) * rateValue,
      taxable: taxable,
    );
    setState(() => _lines[index] = updated);
    _amounts.set(updated.id, updated.amount);
  }

  double _parse(TextEditingController c) =>
      double.tryParse(c.text.trim().replaceAll(',', '')) ?? 0;

  BillModel _compose() => (_draft ?? BillModel(
        id: IdGenerator.generateId(),
        billDate: _billDate.toIso8601String(),
        customerName: '',
        createdAt: '',
      )).copyWith(
        billDate: _billDate.toIso8601String(),
        bookingId: _booking?.id ?? '',
        bookingNo: _booking?.bookingNo ?? '',
        customerId: _customerId,
        customerName: _customerName.text.trim(),
        customerPhone: _customerPhone.text.trim(),
        customerGst: _customerGst.text.trim().toUpperCase(),
        customerAddress: _customerAddress,
        customerCity: _customerCity,
        customerState: _customerState,
        customerPincode: _customerPincode,
        periodFrom: _periodFrom == null ? '' : _isoDate(_periodFrom!),
        periodTo: _periodTo == null ? '' : _isoDate(_periodTo!),
        dueDate: _dueDate == null ? '' : _isoDate(_dueDate!),
        discountValue: _parse(_discount),
        gstPercent: _parse(_gstPercent),
        notes: _notes.text.trim(),
        lines: List.of(_lines),
      );

  static String _isoDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// Re-derives the storage line whenever the record or the period
  /// changes, leaving every other line the operator added alone.
  void _refreshStorageLine() {
    final booking = _booking;
    final from = _periodFrom;
    var to = _periodTo;
    _lines.removeWhere((l) => l.chargeName == 'Storage Charge');
    if (booking == null || from == null || to == null || booking.rentRate <= 0) return;
    // Never charge past the day the goods went out.
    to = StorageChargeCalculator.clampPeriodEnd(booking, to);
    _periodTo = to;
    if (to.isBefore(from)) return;

    _lines.insert(
      0,
      StorageChargeCalculator.line(
        booking,
        id: IdGenerator.generateId(),
        from: from,
        to: to,
      ),
    );
  }

  Future<void> _pickBooking() async {
    final selected = await showModalBottomSheet<StorageBookingModel>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(
              title: Text('Bill against which storage?',
                  style: TextStyle(fontWeight: FontWeight.bold)),
            ),
            ListTile(
              leading: const Icon(Icons.receipt_long_outlined),
              title: const Text('No storage record'),
              subtitle: const Text('A one-off bill'),
              onTap: () => Navigator.pop(sheetContext, null),
            ),
            const Divider(height: 1),
            for (final booking in _openBookings)
              ListTile(
                leading: const Icon(Icons.inventory_2_outlined),
                title: Text('${booking.bookingNo}  •  ${booking.customerName}'),
                subtitle: Text(
                  booking.rentRate > 0
                      ? '₹${_num(booking.rentRate)} ${booking.rentBasis.rateHint}'
                          '${_billedUptoLabel(booking.rentBilledUpto)}'
                      : 'No rate set',
                ),
                onTap: () => Navigator.pop(sheetContext, booking),
              ),
          ],
        ),
      ),
    );

    if (!mounted) return;

    setState(() {
      _booking = selected;
      if (selected != null) {
        _customerId = selected.customerId;
        _customerName.text = selected.customerName;
        _customerPhone.text = selected.customerPhone;
        _customerGst.text = selected.customerGst;
        _customerAddress = selected.customerAddress;
        _customerCity = selected.customerCity;
        _customerState = selected.customerState;
        _customerPincode = selected.customerPincode;
        _periodFrom = StorageChargeCalculator.nextPeriodStart(selected);
        _periodTo = StorageChargeCalculator.clampPeriodEnd(
          selected,
          _periodTo ?? DateTime.now(),
        );
        _refreshStorageLine();
      }
    });
  }

  Future<void> _addCharge() async {
    final heads = await ChargeHeadRepository.instance.getAll();
    if (!mounted) return;

    final nameController = TextEditingController();
    final amountController = TextEditingController();
    var taxable = true;

    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Add Charge'),
          content: SingleChildScrollView(
            // Room for the first field's floating label, which the
            // scroll view would otherwise clip.
            padding: const EdgeInsets.only(top: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final head in heads.where((h) => h.chargeName != 'Storage Rent'))
                      ActionChip(
                        label: Text(head.chargeName, style: const TextStyle(fontSize: 12)),
                        onPressed: () => setDialogState(() {
                          nameController.text = head.chargeName;
                          if (head.defaultAmount > 0) {
                            amountController.text = _num(head.defaultAmount);
                          }
                          taxable = head.taxable;
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  textInputAction: TextInputAction.next,
                  controller: nameController,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(labelText: 'Charge *'),
                ),
                const SizedBox(height: 10),
                TextField(
                  textInputAction: TextInputAction.next,
                  controller: amountController,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Amount (₹)'),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: taxable,
                  title: const Text('GST applies'),
                  onChanged: (v) => setDialogState(() => taxable = v ?? true),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                if (nameController.text.trim().isEmpty) return;
                Navigator.pop(dialogContext, true);
              },
              child: const Text('Add'),
            ),
          ],
        ),
      ),
    );

    if (saved != true) return;

    final amount = double.tryParse(amountController.text.trim()) ?? 0;
    final line = BillLineModel(
      id: IdGenerator.generateId(),
      chargeName: nameController.text.trim(),
      quantity: 1,
      rate: amount,
      amount: amount,
      taxable: taxable,
    );
    setState(() {
      _lines.add(line);
      _focusLineId = line.id;
    });
  }

  /// Puts what the operator accepted on the voice sheet into the bill.
  /// The storage line is still worked out from the agreed rate - a
  /// spoken one never overwrites the calculated one.
  Future<void> _fillByVoice() async {
    final spoken = await VoiceEntrySheet.show<VoiceBillDraft>(
      context,
      recipe: VoiceRecipe(
        example: 'Rajesh Kumar, ek October se atharah October tak, '
            'storage teen hazaar, mazdoori paanch sau, GST atharah percent',
        parse: (text) => VoiceBillParser().parse(text),
      ),
    );
    if (spoken == null || !mounted) return;

    setState(() {
      markVoice(spoken.fields);
      if (spoken.customerName != null) {
        _customerName.text = spoken.customerName!;
        _customerId = '';
        nameSeed++;
      }
      if (spoken.customerPhone != null) {
        _customerPhone.text = spoken.customerPhone!;
      }
      if (spoken.periodFrom != null) _periodFrom = spoken.periodFrom;
      if (spoken.periodTo != null) _periodTo = spoken.periodTo;
      if (spoken.periodFrom != null || spoken.periodTo != null) {
        _refreshStorageLine();
      }

      for (final charge in spoken.charges) {
        final alreadyCalculated = charge.name == 'Storage Charge' &&
            _lines.any((l) => l.chargeName == 'Storage Charge');
        if (alreadyCalculated) continue;
        _lines.add(BillLineModel(
          id: IdGenerator.generateId(),
          chargeName: charge.name,
          quantity: 1,
          rate: charge.amount,
          amount: charge.amount,
        ));
      }

      if (spoken.discount != null) _discount.text = _num(spoken.discount!);
      if (spoken.gstPercent != null) _gstPercent.text = _num(spoken.gstPercent!);
    });
    for (final line in _lines) {
      _amounts.set(line.id, line.amount);
    }

    announceVoice(spoken.fields.length);
  }

  Future<void> _pickDate({
    required DateTime initial,
    required ValueChanged<DateTime> onPicked,
  }) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2015),
      lastDate: DateTime(2100),
    );
    if (picked != null) {
      setState(() {
        onPicked(picked);
        _refreshStorageLine();
      });
    }
  }

  Future<void> _save() async {
    if (_customerName.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter the customer name.')),
      );
      return;
    }
    if (_lines.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add at least one charge.')),
      );
      return;
    }

    // 180 is a plausible double-tap of 18 and would be applied
    // verbatim; a discount above the subtotal silently clamps the bill
    // to zero (BillModel) with nothing on screen to explain it.
    final gst = _parse(_gstPercent);
    if (gst < 0 || gst > 100) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('GST % must be between 0 and 100.')),
      );
      return;
    }

    final draftBill = _compose();
    if (draftBill.discountValue > draftBill.subtotal) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'The discount is more than the bill - the total would be zero.',
          ),
        ),
      );
      return;
    }

    setState(() => _saving = true);
    try {
      final saved = await BillingRepository.instance
          .saveBill(_compose(), interState: _gstSplit.interState);
      if (!mounted) return;
      voiceFilled.clear();
      // A new bill opens straight on its PDF, ready to share; an edit
      // goes back to the screen it came from.
      if (_isEdit) {
        context.pop(saved.id);
      } else {
        context.pushReplacement('/bill-pdf', extra: saved.id);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      showSaveProblem(context, error);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Priced here as well as on save - including the same
    // unregistered-company GST drop BillingRepository.saveBill
    // applies - so the total on screen is exactly what gets saved.
    final preview = _loading
        ? null
        : _compose()
            .copyWith(gstPercent: _gstRegistered ? _parse(_gstPercent) : 0)
            .recalculated(interState: _gstSplit.interState ?? false);

    return Scaffold(
      appBar: AppBar(
        title: Text(_isEdit ? 'Edit Bill' : 'New Storage Bill'),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'Bol kar bhariye',
            icon: const Icon(Icons.mic_none),
            onPressed: _loading ? null : _fillByVoice,
          ),
        ],
      ),
      bottomNavigationBar: preview == null
          ? null
          : SafeArea(
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  border: Border(top: BorderSide(color: Brand.line)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('Bill total',
                              style: TextStyle(fontSize: 12, color: Brand.inkMuted)),
                          Text(
                            '₹${preview.grandTotal.toStringAsFixed(2)}',
                            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: _saving ? null : _save,
                      icon: _saving
                          ? const SizedBox(
                              width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.save_outlined),
                      label: Text(_isEdit ? 'Save changes' : 'Save bill'),
                    ),
                  ],
                ),
              ),
            ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                OutlinedButton.icon(
                  onPressed: _fillByVoice,
                  icon: const Icon(Icons.mic_none),
                  label: const Text('Bol kar bhariye'),
                ),
                const SizedBox(height: 18),
                _section('Storage'),
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.inventory_2_outlined),
                    title: Text(_booking == null
                        ? 'No storage record'
                        : '${_booking!.bookingNo}  •  ${_booking!.customerName}'),
                    subtitle: Text(_booking == null
                        ? 'Tap to bill against a customer\'s storage'
                        : '₹${_num(_booking!.rentRate)} ${_booking!.rentBasis.rateHint}'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _pickBooking,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _dateTile('Period from', _periodFrom,
                          () => _pickDate(initial: _periodFrom ?? DateTime.now(),
                              onPicked: (d) => _periodFrom = d),
                          kind: VoiceFieldKind.periodFrom),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _dateTile('Period to', _periodTo,
                          () => _pickDate(initial: _periodTo ?? DateTime.now(),
                              onPicked: (d) => _periodTo = d),
                          kind: VoiceFieldKind.periodTo),
                    ),
                  ],
                ),
                const SizedBox(height: 20),

                _section('Customer'),
                CustomerNameField(
                  key: ValueKey('bill-customer-$nameSeed'),
                  controller: _customerName,
                  label: 'Customer name *',
                  highlight: cameFromVoice(VoiceFieldKind.customerName),
                  onChanged: (_) => typedOver(VoiceFieldKind.customerName),
                  onSelected: (s) => setState(() {
                    _customerId = s.customerId;
                    if (_customerPhone.text.trim().isEmpty) _customerPhone.text = s.phone;
                    if (_customerGst.text.trim().isEmpty) _customerGst.text = s.gst;
                    _customerAddress = s.address;
                    _customerCity = s.city;
                    _customerState = s.state;
                    _customerPincode = s.pincode;
                  }),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        textInputAction: TextInputAction.next,
                        controller: _customerPhone,
                        keyboardType: TextInputType.phone,
                        onChanged: (_) =>
                            typedOver(VoiceFieldKind.customerPhone),
                        decoration: voiceDecoration(
                            'Mobile', VoiceFieldKind.customerPhone),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        textInputAction: TextInputAction.next,
                        controller: _customerGst,
                        textCapitalization: TextCapitalization.characters,
                        decoration: const InputDecoration(labelText: 'GST No. (if any)'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),

                _section('Charges'),
                const Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: Text(
                    'Type the amount on each row. Next on the keyboard moves '
                    'to the row below. Tap a name for quantity, rate or details.',
                    style: TextStyle(fontSize: 12, color: Brand.inkMuted),
                  ),
                ),
                for (var i = 0; i < _lines.length; i++)
                  ChargeLineRow(
                    key: ValueKey('line-${_lines[i].id}'),
                    name: _lines[i].chargeName,
                    subtitle: _lines[i].description.isEmpty
                        ? (_lines[i].quantity != 1
                            ? '${_num(_lines[i].quantity)} x ₹${_num(_lines[i].rate)}'
                            : null)
                        : _lines[i].description,
                    amount: _amounts.of(_lines[i].id, _lines[i].amount),
                    onChanged: (text) => _amountTyped(i, text),
                    autofocus: _focusLineId == _lines[i].id,
                    onDetails: () => _editLine(i),
                    onRemove: () => setState(() {
                      _amounts.remove(_lines[i].id);
                      _lines.removeAt(i);
                    }),
                  ),
                OutlinedButton.icon(
                  onPressed: _addFromHeads,
                  icon: const Icon(Icons.add),
                  label: const Text('Add charge'),
                ),
                const SizedBox(height: 20),

                _section('Bill'),
                Row(
                  children: [
                    Expanded(
                      child: _dateTile('Bill date', _billDate,
                          () => _pickDate(initial: _billDate, onPicked: (d) => _billDate = d)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _dateTile('Due date', _dueDate,
                          () => _pickDate(initial: _dueDate ?? DateTime.now(),
                              onPicked: (d) => _dueDate = d)),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        textInputAction: TextInputAction.next,
                        controller: _discount,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        onChanged: (_) {
                          typedOver(VoiceFieldKind.discount);
                          setState(() {});
                        },
                        decoration: voiceDecoration(
                            'Discount (₹)', VoiceFieldKind.discount),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: GstRateField(
                        controller: _gstPercent,
                        onChanged: () {
                          typedOver(VoiceFieldKind.gstPercent);
                          setState(() {});
                        },
                        decoration:
                            voiceDecoration('GST %', VoiceFieldKind.gstPercent),
                      ),
                    ),
                  ],
                ),
                if (!_gstRegistered && _parse(_gstPercent) > 0)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: Text(
                      'No GSTIN on the company profile - GST will not be '
                      'added to this bill.',
                      style: TextStyle(fontSize: 12, color: Brand.inkMuted),
                    ),
                  ),
                if (_parse(_gstPercent) > 0) ...[
                  const SizedBox(height: 12),
                  GstSplitField(
                    value: _gstSplit,
                    onChanged: (split) => setState(() => _gstSplit = split),
                  ),
                ],
                const SizedBox(height: 12),
                TextField(
                  controller: _notes,
                  maxLines: 2,
                  decoration: const InputDecoration(labelText: 'Note printed on the bill'),
                ),
                const SizedBox(height: 24),
              ],
            ),
    );
  }

  Widget _dateTile(String label, DateTime? value, VoidCallback onTap,
      {VoiceFieldKind? kind}) {
    final touched = kind != null && cameFromVoice(kind);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          suffixIcon: const Icon(Icons.calendar_today_outlined, size: 18),
          filled: touched,
          fillColor: touched
              ? Theme.of(context)
                  .colorScheme
                  .primaryContainer
                  .withValues(alpha: 0.45)
              : null,
        ),
        child: Text(value == null ? 'Not set' : _dateFormat.format(value)),
      ),
    );
  }

  Widget _section(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        title.toUpperCase(),
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.bold,
              letterSpacing: 0.5,
            ),
      ),
    );
  }
}
