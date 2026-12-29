import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../app/theme/brand.dart';
import '../../../core/subscription/subscription_status.dart';
import '../../../core/subscription/super_admin_scope.dart';
import '../../company/services/app_id_counter_service.dart';
import '../models/payment_transaction_model.dart';
import '../models/subscription_model.dart';
import '../repositories/payment_transaction_repository.dart';
import '../repositories/subscription_repository.dart';
import '../repositories/subscription_settings_repository.dart';
import '../services/app_user_presence_service.dart';
import '../utils/signup_counts.dart';

/// Section 14's Super Admin Dashboard.
///
/// WHERE THE FIGURES COME FROM: the company tiles are genuinely
/// cross-company, read from Firestore through SubscriptionRepository.
/// getAllAcrossCompanies().
///
/// SECURITY NOTE: the router's own redirect guard (AppRouter's
/// _superAdminRoutes) is the primary protection against a normal user
/// reaching this screen at all. The _isSuperAdmin check below is a
/// second, independent layer - this screen never assumes it was only
/// ever reached through the router.
class SuperAdminDashboardScreen extends StatefulWidget {
  const SuperAdminDashboardScreen({super.key});

  @override
  State<SuperAdminDashboardScreen> createState() =>
      _SuperAdminDashboardScreenState();
}

class _SuperAdminDashboardScreenState
    extends State<SuperAdminDashboardScreen> {
  static final _joinedFormat = DateFormat('dd MMM yyyy');

  List<SubscriptionModel> _subscriptions = [];

  /// Payments a customer has submitted, waiting for the Super Admin to
  /// check them against their bank statement and verify or reject -
  /// see /super-admin/payment-queue.
  List<PaymentTransactionModel> _pendingPayments = [];

  /// Null when the list could not be read - shown as unknown, not 0.
  List<AppUserRecord>? _appUsers;

  int _warningDays = 30;
  bool _loading = true;
  bool _isSuperAdmin = false;

  /// Live company list: a PDF made or a status changed on any phone
  /// shows here within seconds, without pulling to refresh.
  StreamSubscription<List<SubscriptionModel>>? _live;

  final _companySearchController = TextEditingController();
  String _companyQuery = '';

  /// null = All. Otherwise one of the four buckets the stat tiles
  /// above already count, so a tap on a tile and this filter agree.
  String? _companyFilter;

  @override
  void initState() {
    super.initState();
    _companySearchController.addListener(() {
      setState(() => _companyQuery = _companySearchController.text.trim());
    });
    Future.microtask(_load);
  }

  @override
  void dispose() {
    _live?.cancel();
    _companySearchController.dispose();
    super.dispose();
  }

  void _watch() {
    if (_live != null) return;
    _live = SubscriptionRepository.instance.watchAllAcrossCompanies().listen(
      (subscriptions) {
        if (mounted) setState(() => _subscriptions = subscriptions);
      },
      onError: (Object error) =>
          debugPrint('Live company list stopped: $error'),
    );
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

    final subscriptions =
        await SubscriptionRepository.instance.getAllAcrossCompanies();
    List<PaymentTransactionModel> pendingPayments = [];
    try {
      pendingPayments =
          await PaymentTransactionRepository.instance.getAllUnderReview();
    } catch (error) {
      debugPrint('Pending payments not read: $error');
    }
    List<AppUserRecord>? appUsers;
    try {
      appUsers = await AppUserPresenceService.instance.getAll();
    } catch (error) {
      debugPrint('Sign-in records not read: $error');
    }
    final settings = await SubscriptionSettingsRepository.instance.get();
    final warning = settings.expiryWarningDays;

    if (!mounted) return;

    setState(() {
      _subscriptions = subscriptions;
      _pendingPayments = pendingPayments;
      _appUsers = appUsers;
      if (warning.isNotEmpty) {
        _warningDays = warning.reduce((a, b) => a > b ? a : b);
      }
      _isSuperAdmin = true;
      _loading = false;
    });
    _watch();
  }

  // From expiryDate, not only the stored status: a lapsed record keeps
  // status ACTIVE in the cloud (only a Super Admin may change a status),
  // and EXPIRING_SOON is never stored at all.
  bool _isLive(SubscriptionModel s) =>
      s.status.grantsFullAccess && !s.hasLapsed;

  int get _activeCount => _subscriptions.where(_isLive).length;

  int get _trialCount => _subscriptions
      .where((s) => s.status == SubscriptionStatus.limited)
      .length;

  int get _expiredCount => _subscriptions
      .where((s) =>
          s.status == SubscriptionStatus.expired ||
          (s.status.grantsFullAccess && s.hasLapsed))
      .length;

  /// Companies that entered someone's referral code.
  List<SubscriptionModel> get _referred =>
      _subscriptions.where((s) => s.referredBy.isNotEmpty).toList();

  List<SubscriptionModel> get _pendingReferrals =>
      _referred.where((s) => s.referralPending).toList();

  static String _label(SubscriptionModel s) {
    final name = s.companyName.trim();
    final code = s.companyCode.trim();
    final id = AppIdCounterService.isAssigned(code) ? 'App ID $code' : '';
    if (name.isEmpty) return id.isEmpty ? s.companyId : id;
    return id.isEmpty ? name : '$name ($id)';
  }

  /// Who referred whom, pending first. A row opens the company's
  /// details, where the bonus can be given by hand.
  void _showReferrals() {
    final byNumber = {
      for (final s in _subscriptions)
        if (AppIdCounterService.numberIn(s.companyCode) != null)
          AppIdCounterService.numberIn(s.companyCode)!: s,
    };
    SubscriptionModel? referrerOf(SubscriptionModel friend) {
      final number = AppIdCounterService.numberIn(friend.referredBy);
      return number == null ? null : byNumber[number];
    }

    final rows = [
      ..._pendingReferrals,
      ..._referred.where((s) => !s.referralPending),
    ];

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        minChildSize: 0.3,
        maxChildSize: 0.95,
        builder: (context, controller) => ListView(
          controller: controller,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          children: [
            Text(
              'Refer & Earn',
              style: Theme.of(context)
                  .textTheme
                  .titleLarge
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            const Text(
              'Every referral is verified before a bonus is given. Open a '
              'pending referral, confirm it with the referring company, '
              'then approve or reject it.',
              style: TextStyle(fontSize: 12.5, color: Brand.inkMuted),
            ),
            const SizedBox(height: 12),
            if (rows.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Text('No referrals yet.', textAlign: TextAlign.center),
              )
            else
              for (final friend in rows)
                Card(
                  child: ListTile(
                    title: Text(_label(friend)),
                    subtitle: Text(
                      'Referred by ${referrerOf(friend) == null ? 'App ID ${friend.referredBy} (not registered)' : _label(referrerOf(friend)!)}'
                      '${(referrerOf(friend)?.ownerMobile ?? '').isEmpty ? '' : ' • ${referrerOf(friend)!.ownerMobile}'}\n'
                      '${friend.status.label}',
                    ),
                    isThreeLine: true,
                    trailing: _referralChip(friend),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      context.push(
                        '/super-admin/company-detail',
                        extra: friend,
                      );
                    },
                  ),
                ),
          ],
        ),
      ),
    );
  }

  Widget _referralChip(SubscriptionModel friend) {
    final (text, color) = friend.referralRewarded
        ? ('Given', Brand.mintInk)
        : friend.referralRejected
            ? ('Rejected', Brand.coralInk)
            : ('Pending', Brand.amberInk);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  bool _isExpiringSoon(SubscriptionModel s) {
    final last = s.expiresOn;
    if (!_isLive(s) || last == null) return false;
    final today = DateTime.now();
    final start = DateTime(today.year, today.month, today.day);
    return last.difference(start).inDays <= _warningDays;
  }

  /// Live, with the last day within the largest expiry-warning window.
  int get _expiringSoonCount => _subscriptions.where(_isExpiringSoon).length;

  bool _matchesFilter(SubscriptionModel s) {
    switch (_companyFilter) {
      case 'active':
        return _isLive(s);
      case 'trial':
        return s.status == SubscriptionStatus.limited;
      case 'expiring':
        return _isExpiringSoon(s);
      case 'expired':
        return s.status == SubscriptionStatus.expired ||
            (s.status.grantsFullAccess && s.hasLapsed);
      default:
        return true;
    }
  }

  bool _matchesQuery(SubscriptionModel s) {
    if (_companyQuery.isEmpty) return true;
    final query = _companyQuery.toLowerCase();
    return s.companyName.toLowerCase().contains(query) ||
        s.ownerMobile.contains(query) ||
        s.companyCode.toLowerCase().contains(query) ||
        s.companyId.toLowerCase().contains(query);
  }

  List<SubscriptionModel> get _visibleCompanies =>
      _subscriptions.where((s) => _matchesFilter(s) && _matchesQuery(s)).toList();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Brand.paper,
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
              : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: EdgeInsets.zero,
                children: [
                  _header(context),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _loginsCard(),

                        const SizedBox(height: 16),

                        GridView.count(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          crossAxisCount: 2,
                          crossAxisSpacing: 10,
                          mainAxisSpacing: 10,
                          childAspectRatio: 1.5,
                          children: [
                            _statTile(
                              'Total Companies',
                              '${_subscriptions.length}',
                              icon: Icons.apartment_outlined,
                              bg: Brand.skySoft,
                              ink: Brand.skyInk,
                            ),
                            _statTile(
                              'Active',
                              '$_activeCount',
                              icon: Icons.check_circle_outline,
                              bg: Brand.mintSoft,
                              ink: Brand.mintInk,
                            ),
                            _statTile(
                              'Trial / Limited',
                              '$_trialCount',
                              icon: Icons.hourglass_bottom_outlined,
                              bg: Brand.chip,
                              ink: Brand.navy,
                            ),
                            _statTile(
                              'Expiring Soon',
                              '$_expiringSoonCount',
                              icon: Icons.access_time,
                              bg: Brand.amberSoft,
                              ink: Brand.amberInk,
                            ),
                            _statTile(
                              'Expired',
                              '$_expiredCount',
                              icon: Icons.cancel_outlined,
                              bg: Brand.coralSoft,
                              ink: Brand.coralInk,
                            ),
                            _statTile(
                              'Pending Payments',
                              '${_pendingPayments.length}',
                              icon: Icons.pending_actions_outlined,
                              bg: Brand.coralSoft,
                              ink: Brand.coralDeep,
                            ),
                          ],
                        ),

                        const SizedBox(height: 20),

                        _sectionTitle('Admin Tools'),
                        const SizedBox(height: 10),

                        _actionTile(
                          icon: Icons.verified_user_outlined,
                          iconBg: Brand.navy,
                          title: 'Authorize Subscription',
                          subtitle: 'Search by mobile number, then authorize/'
                              'renew/extend/suspend/cancel',
                          onTap: () => context.push('/super-admin/authorize'),
                        ),
                        const SizedBox(height: 10),

                        _actionTile(
                          icon: Icons.hourglass_top_outlined,
                          iconBg: Brand.coralDeep,
                          title: 'Payment Verification Queue',
                          subtitle: _pendingPayments.isEmpty
                              ? 'Nothing awaiting review'
                              : '${_pendingPayments.length} payment'
                                  '${_pendingPayments.length == 1 ? '' : 's'} '
                                  'awaiting review',
                          badge: _pendingPayments.isEmpty
                              ? null
                              : '${_pendingPayments.length}',
                          onTap: () async {
                            await context.push('/super-admin/payment-queue');
                            _load();
                          },
                        ),
                        const SizedBox(height: 10),

                        _actionTile(
                          icon: Icons.card_giftcard,
                          iconBg: const Color(0xffB7791F),
                          title: 'Refer & Earn',
                          subtitle: '${_referred.length} referred  •  '
                              '${_pendingReferrals.length} awaiting '
                              'verification',
                          badge: _pendingReferrals.isEmpty
                              ? null
                              : '${_pendingReferrals.length}',
                          onTap: _showReferrals,
                        ),
                        const SizedBox(height: 10),

                        _actionTile(
                          icon: Icons.tune,
                          iconBg: Brand.inkMuted,
                          title: 'Plans & Settings',
                          subtitle:
                              'Pricing, UPI/QR, demo limits, watermark',
                          onTap: () => context.push('/super-admin/settings'),
                        ),

                        const SizedBox(height: 20),

                        _sectionTitle('Companies'),
                        const SizedBox(height: 10),

                        if (_subscriptions.isNotEmpty) ...[
                          TextField(
                            controller: _companySearchController,
                            decoration: InputDecoration(
                              hintText: 'Search by name, mobile or App ID',
                              prefixIcon: const Icon(Icons.search),
                              suffixIcon: _companyQuery.isEmpty
                                  ? null
                                  : IconButton(
                                      icon: const Icon(Icons.clear),
                                      onPressed: _companySearchController.clear,
                                    ),
                              isDense: true,
                            ),
                          ),
                          const SizedBox(height: 10),
                          SizedBox(
                            height: 34,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              children: [
                                _filterChip('All', null),
                                _filterChip('Active', 'active'),
                                _filterChip('Trial', 'trial'),
                                _filterChip('Expiring', 'expiring'),
                                _filterChip('Expired', 'expired'),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],

                        if (_subscriptions.isEmpty)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 16),
                            child: Text('No subscription records yet.'),
                          )
                        else if (_visibleCompanies.isEmpty)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 16),
                            child: Text('No company matches this search/filter.'),
                          )
                        else
                          for (final subscription in _visibleCompanies)
                            _companyTile(subscription),
                      ],
                    ),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _header(BuildContext context) {
    return ClipRRect(
      borderRadius: const BorderRadius.only(
        bottomLeft: Radius.circular(28),
        bottomRight: Radius.circular(28),
      ),
      child: Container(
        padding: EdgeInsets.fromLTRB(
          16,
          MediaQuery.of(context).padding.top + 12,
          16,
          22,
        ),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Brand.navy, Brand.navyDeep],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: Row(
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_back, color: Colors.white),
              onPressed: () =>
                  context.canPop() ? context.pop() : context.go('/dashboard'),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Super Admin',
                    style: TextStyle(
                      fontSize: 13,
                      color: Brand.inkOnNavyMuted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Text(
                    'Platform Dashboard',
                    style: TextStyle(
                      fontSize: 20,
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.08),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.shield_outlined, color: Brand.green),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(String text) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w800,
        color: Brand.ink,
      ),
    );
  }

  Widget _filterChip(String label, String? value) {
    final selected = _companyFilter == value;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => setState(() => _companyFilter = value),
        selectedColor: Brand.navy,
        labelStyle: TextStyle(
          color: selected ? Colors.white : Brand.ink,
          fontWeight: FontWeight.w700,
          fontSize: 12.5,
        ),
        backgroundColor: Brand.chip,
        side: BorderSide(color: selected ? Brand.navy : Brand.line),
      ),
    );
  }

  Widget _actionTile({
    required IconData icon,
    required Color iconBg,
    required String title,
    required String subtitle,
    String? badge,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Brand.card,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Brand.line),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: iconBg,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: Colors.white, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: Brand.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Brand.inkMuted,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (badge != null)
                Container(
                  margin: const EdgeInsets.only(right: 6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Brand.coralDeep,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    badge,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
                ),
              const Icon(Icons.chevron_right, color: Brand.inkMuted),
            ],
          ),
        ),
      ),
    );
  }

  Widget _companyTile(SubscriptionModel subscription) {
    final (statusBg, statusInk) = switch (subscription.status) {
      _ when _isLive(subscription) => (Brand.mintSoft, Brand.mintInk),
      SubscriptionStatus.limited => (Brand.chip, Brand.navy),
      _ => (Brand.coralSoft, Brand.coralInk),
    };

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Brand.card,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => context.push(
            '/super-admin/company-detail',
            extra: subscription,
          ),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Brand.line),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        subscription.companyName.isNotEmpty
                            ? subscription.companyName
                            : 'Company name not set yet',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontStyle: subscription.companyName.isNotEmpty
                              ? FontStyle.normal
                              : FontStyle.italic,
                          color: Brand.ink,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _companySubtitle(subscription),
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: Brand.inkMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: statusBg,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    subscription.status.label,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: statusInk,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _companySubtitle(SubscriptionModel subscription) {
    final joined = SignupCounts.joinedOn(subscription);
    return [
      subscription.status.label,
      if (subscription.ownerMobile.isNotEmpty) subscription.ownerMobile,
      if (joined != null) 'Joined ${_joinedFormat.format(joined)}',
      '${subscription.pdfTotal} PDF${subscription.pdfTotal == 1 ? '' : 's'}',
      if (subscription.referredBy.isNotEmpty)
        'Referred by ${subscription.referredBy}'
            '${subscription.referralPending ? ' (to verify)' : ''}',
    ].join('  ·  ');
  }

  Widget _loginsCard() {
    final users = _appUsers;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: Brand.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Brand.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            users == null ? '-' : '${users.length}',
            style: const TextStyle(
              fontSize: 32,
              fontWeight: FontWeight.bold,
              color: Brand.navy,
            ),
          ),
          const SizedBox(height: 2),
          const Text(
            'Downloaded and logged in',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: Brand.ink,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            users == null
                ? 'Could not read the login list. Pull down to try again.'
                : 'Someone who logged in on an older version is counted '
                    'the next time they open the app.',
            style: const TextStyle(fontSize: 12, color: Brand.inkMuted),
          ),
        ],
      ),
    );
  }

  Widget _statTile(
    String label,
    String value, {
    required IconData icon,
    required Color bg,
    required Color ink,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: ink),
          const SizedBox(height: 6),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: ink,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              color: ink.withValues(alpha: 0.85),
              fontWeight: FontWeight.w600,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}
