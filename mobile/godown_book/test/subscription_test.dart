import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:godown_book/core/subscription/document_type.dart';
import 'package:godown_book/core/subscription/sample_documents.dart';
import 'package:godown_book/core/subscription/subscription_access_service.dart';
import 'package:godown_book/core/subscription/subscription_status.dart';
import 'package:godown_book/core/subscription/super_admin_scope.dart';
import 'package:godown_book/core/tenant/tenant_scope.dart';
import 'package:godown_book/features/subscription/repositories/subscription_repository.dart';
import 'package:godown_book/features/subscription/repositories/subscription_settings_repository.dart';
import 'package:godown_book/features/subscription/models/subscription_plan_model.dart';
import 'package:godown_book/features/subscription/services/platform_settings_service.dart';
import 'package:godown_book/core/document_theme/pdf_page_kit.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/test_database.dart';

const _quarterly = SubscriptionPlanModel(
  id: 'PLAN_QUARTERLY',
  code: 'PLAN_QUARTERLY',
  name: 'Quarterly',
  durationMonths: 3,
  price: 699,
);

void main() {
  late Database db;
  final repo = SubscriptionRepository.instance;
  final access = SubscriptionAccessService.instance;

  setUp(() async {
    db = await openTestDatabase();
    SubscriptionRepository.firestoreOverride = FakeFirebaseFirestore();
    SubscriptionRepository.currentUidOverride = 'uid-test';
    SuperAdminScope.overrideForTesting(true);
  });

  tearDown(() async {
    SubscriptionRepository.firestoreOverride = null;
    SubscriptionRepository.currentUidOverride = null;
    SuperAdminScope.overrideForTesting(null);
    await db.close();
  });

  test('a new company starts limited, with no free copies used', () async {
    final subscription = await repo.getOrCreateForCompany(TenantScope.companyId);

    expect(subscription.status, SubscriptionStatus.limited);
    expect(subscription.ownerUid, 'uid-test');
    expect(await access.isSubscriptionActive(), isFalse);
    expect(await access.isLimitedMode(), isTrue);
  });

  test('the free allowance is two per document type, counted separately', () async {
    final settings = await SubscriptionSettingsRepository.instance.get();
    expect(settings.demoGenerationLimit, 2);

    expect(await access.getRemainingDemoGenerations(DocumentType.bill), 2);

    await access.recordDemoGeneration(DocumentType.bill);
    expect(await access.getRemainingDemoGenerations(DocumentType.bill), 1);
    // A different document type keeps its own count.
    expect(await access.getRemainingDemoGenerations(DocumentType.quotation), 2);

    await access.recordDemoGeneration(DocumentType.bill);
    expect(await access.getRemainingDemoGenerations(DocumentType.bill), 0);

    // Never goes negative, even if a caller records one more.
    await access.recordDemoGeneration(DocumentType.bill);
    expect(await access.getRemainingDemoGenerations(DocumentType.bill), 0);
    expect(await access.getRemainingDemoGenerations(DocumentType.storageReceipt), 2);
  });

  test('the limit follows the Super Admin setting, never a number in a screen',
      () async {
    final settings = await SubscriptionSettingsRepository.instance.get();
    await SubscriptionSettingsRepository.instance
        .save(settings.copyWith(demoGenerationLimit: 5));

    expect(await access.getRemainingDemoGenerations(DocumentType.quotation), 5);

    await access.recordDemoGeneration(DocumentType.quotation);
    expect(await access.getRemainingDemoGenerations(DocumentType.quotation), 4);
  });

  // Relative to "today" rather than a fixed calendar date, so this
  // suite keeps passing as real time passes - a subscription that
  // started 10 days ago and runs a 3-month term is always still
  // active "today", whenever "today" actually is.
  final start = DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day)
      .subtract(const Duration(days: 10));
  DateTime expiryAfter(DateTime from, int months) =>
      DateTime(from.year, from.month + months, from.day)
          .subtract(const Duration(days: 1));

  test('activating a subscription unlocks unlimited documents', () async {
    await repo.getOrCreateForCompany(TenantScope.companyId);
    await access.recordDemoGeneration(DocumentType.bill);
    await access.recordDemoGeneration(DocumentType.bill);
    expect(await access.getRemainingDemoGenerations(DocumentType.bill), 0);

    final activated = await repo.activate(
      companyId: TenantScope.companyId,
      plan: _quarterly,
      paymentReference: 'UTR123456',
      paymentMethod: 'MANUAL_UPI',
      authorizedByMobileNumber: '9999999999',
      explicitStartDate: start,
    );

    expect(activated.status, SubscriptionStatus.active);
    expect(DateTime.parse(activated.startDate!), start);
    // Three months from the start date runs to the day before that
    // date next falls, one quarter on.
    expect(DateTime.parse(activated.expiryDate!), expiryAfter(start, 3));
    expect(await access.isSubscriptionActive(), isTrue);
    expect(await access.canGenerateDocument(DocumentType.bill), isTrue);
  });

  test('renewing runs from the day after the current expiry', () async {
    await repo.getOrCreateForCompany(TenantScope.companyId);
    await repo.activate(
      companyId: TenantScope.companyId,
      plan: _quarterly,
      paymentReference: 'UTR1',
      paymentMethod: 'MANUAL_UPI',
      authorizedByMobileNumber: '9999999999',
      explicitStartDate: start,
    );

    final renewed = await repo.activate(
      companyId: TenantScope.companyId,
      plan: _quarterly,
      paymentReference: 'UTR2',
      paymentMethod: 'MANUAL_UPI',
      authorizedByMobileNumber: '9999999999',
    );

    // The first period is kept; only the expiry moves out by a term,
    // starting the day after the old expiry.
    final firstExpiry = expiryAfter(start, 3);
    expect(DateTime.parse(renewed.startDate!), start);
    expect(
      DateTime.parse(renewed.expiryDate!),
      expiryAfter(firstExpiry.add(const Duration(days: 1)), 3),
    );

    final history = await repo.getHistory(TenantScope.companyId);
    expect(history.length, 2);
    expect(history.map((h) => h.paymentReference), containsAll(['UTR1', 'UTR2']));
  });

  test('a lapsed subscription stops granting access and is marked expired',
      () async {
    await repo.getOrCreateForCompany(TenantScope.companyId);
    await repo.activate(
      companyId: TenantScope.companyId,
      plan: _quarterly,
      paymentReference: 'UTR1',
      paymentMethod: 'MANUAL_UPI',
      authorizedByMobileNumber: '9999999999',
      explicitStartDate: DateTime(2024, 1, 1),
    );

    expect(await access.isSubscriptionActive(), isFalse);
    expect(await access.getRemainingDemoGenerations(DocumentType.bill), 2);

    final reloaded = await repo.getOrCreateForCompany(TenantScope.companyId);
    expect(reloaded.status, SubscriptionStatus.expired);
  });

  test('a Super Admin cannot activate a company with no cloud record',
      () async {
    // Before: the offline fallback (owner = the admin, counters zero) was
    // written over the company's record. Now nothing is written at all.
    await expectLater(
      repo.activate(
        companyId: 'company-never-synced',
        plan: _quarterly,
        paymentReference: 'UTR9',
        paymentMethod: 'MANUAL_UPI',
        authorizedByMobileNumber: '9999999999',
      ),
      throwsStateError,
    );
    final doc = await SubscriptionRepository.firestoreOverride!
        .collection('subscriptions')
        .doc('company-never-synced')
        .get();
    expect(doc.exists, isFalse);
  });

  test('activation keeps the owner and the free copies already used',
      () async {
    await repo.getOrCreateForCompany(TenantScope.companyId);
    await access.recordDemoGeneration(DocumentType.bill);

    // The Super Admin acts from another account.
    SubscriptionRepository.currentUidOverride = 'uid-admin';
    await repo.activate(
      companyId: TenantScope.companyId,
      plan: _quarterly,
      paymentReference: 'UTR10',
      paymentMethod: 'MANUAL_UPI',
      authorizedByMobileNumber: '9999999999',
    );

    final data = (await SubscriptionRepository.firestoreOverride!
            .collection('subscriptions')
            .doc(TenantScope.companyId)
            .get())
        .data()!;
    expect(data['ownerUid'], 'uid-test');
    expect(data['status'], 'ACTIVE');
    expect(data['demoGenerationsUsed'], {'bill': 1});
  });

  test('free copies counted offline are never taken back by the cloud',
      () async {
    await repo.getOrCreateForCompany(TenantScope.companyId);
    final cloud = SubscriptionRepository.firestoreOverride!;

    // The cloud is behind this device: it still says no copies used.
    await access.recordDemoGeneration(DocumentType.bill);
    await cloud.collection('subscriptions').doc(TenantScope.companyId).update({
      'demoGenerationsUsed': <String, int>{},
      'demoGenerationsUsedJson': '{}',
    });

    expect(await access.getRemainingDemoGenerations(DocumentType.bill), 1);
    final data = (await cloud
            .collection('subscriptions')
            .doc(TenantScope.companyId)
            .get())
        .data()!;
    expect(data['demoGenerationsUsed'], {'bill': 1});
  });

  group('samples', () {
    test('exist for every document a customer is shown', () {
      for (final type in DocumentType.all) {
        if (type == DocumentType.letterHead) continue;
        expect(SampleDocuments.has(type), isTrue, reason: type);
      }
      expect(SampleDocuments.has(DocumentType.letterHead), isFalse);
    });

    test('render, are marked SAMPLE, and touch no real record', () async {
      // A company with nothing of its own saved: the sample still
      // prints, on a stand-in letterhead.
      for (final type in DocumentType.all.where(SampleDocuments.has)) {
        final bytes = await SampleDocuments.build(type, null);
        expect(String.fromCharCodes(bytes.take(5)), '%PDF-', reason: type);
        expect(bytes.length, greaterThan(1000), reason: type);
      }

      expect(SampleDocuments.watermark, 'SAMPLE');

      // Nothing was written anywhere.
      for (final table in [
        'customers',
        'quotations',
        'storage_bookings',
        'invoices',
        'payments',
        'goods_releases',
      ]) {
        expect(await db.query(table), isEmpty, reason: table);
      }

      // And no free copy was used.
      expect(await access.getRemainingDemoGenerations(DocumentType.bill), 2);
    });
  });

  test('history keeps the amount typed and is read back from the cloud',
      () async {
    await repo.getOrCreateForCompany(TenantScope.companyId);
    await repo.activate(
      companyId: TenantScope.companyId,
      plan: _quarterly,
      paymentReference: 'UTR11',
      paymentMethod: 'MANUAL_UPI',
      authorizedByMobileNumber: '9999999999',
      amount: 599,
    );

    final cloud = await SubscriptionRepository.firestoreOverride!
        .collection('subscriptions')
        .doc(TenantScope.companyId)
        .collection('history')
        .get();
    expect(cloud.docs.length, 1);
    expect(cloud.docs.single.data()['amount'], 599);
    // The Super Admin's own number is not on the company's copy.
    expect(cloud.docs.single.data()['authorized_by_mobile_number'], isNull);

    // A phone that never ran the activation (no local row) still
    // shows the period.
    await db.delete('subscription_history');
    final history = await repo.getHistory(TenantScope.companyId);
    expect(history.single.amount, 599);
    expect(history.single.paymentReference, 'UTR11');
  });

  test('one read answers every subscription question a screen asks',
      () async {
    await repo.getOrCreateForCompany(TenantScope.companyId);
    await access.recordDemoGeneration(DocumentType.bill);

    final state = (await access.currentState())!;
    expect(state.isActive, await access.isSubscriptionActive());
    expect(state.isExpiringSoon, await access.isExpiringSoon());
    expect(state.daysUntilExpiry, await access.daysUntilExpiry());
    expect(state.remainingDemoGenerations(DocumentType.bill),
        await access.getRemainingDemoGenerations(DocumentType.bill));
    expect(state.remainingDemoGenerations(DocumentType.bill), 1);
  });

  test("the Super Admin's published Limited-mode rules reach every phone",
      () async {
    final cloud = FakeFirebaseFirestore();
    PlatformSettingsService.firestoreOverride = cloud;
    addTearDown(() {
      PlatformSettingsService.firestoreOverride = null;
      PdfPageKit.demoWatermarkText = 'DEMO - UNLICENSED COPY';
    });

    // Nothing published: this phone keeps what it has.
    await SubscriptionSettingsRepository.instance.syncPublished();
    expect((await SubscriptionSettingsRepository.instance.get())
        .demoGenerationLimit, 2);

    await cloud.doc('platformSettings/DEFAULT').set({
      'upiId': 'ops@upi',
      'demoGenerationLimit': 4,
      'watermarkText': 'TRIAL COPY',
      'expiryWarningDaysCsv': '10,5',
      'paymentInstructions': 'Send the screenshot on WhatsApp.',
    });
    await SubscriptionSettingsRepository.instance.syncPublished();

    final settings = await SubscriptionSettingsRepository.instance.get();
    expect(settings.demoGenerationLimit, 4);
    expect(settings.watermarkText, 'TRIAL COPY');
    expect(settings.expiryWarningDays, [10, 5]);
    expect(settings.paymentInstructions, 'Send the screenshot on WhatsApp.');
    expect(PdfPageKit.demoWatermark, 'TRIAL COPY');

    await repo.getOrCreateForCompany(TenantScope.companyId);
    expect(await access.getRemainingDemoGenerations(DocumentType.bill), 4);
  });

  test('once a paid period ends, copies are watermarked rather than blocked',
      () async {
    await repo.getOrCreateForCompany(TenantScope.companyId);
    // Never paid: the free copies, then the subscribe prompt.
    expect((await access.currentState())!.hasPaidPeriodEnded, isFalse);

    // A period that ran out long ago.
    await repo.activate(
      companyId: TenantScope.companyId,
      plan: _quarterly,
      paymentReference: 'UTR12',
      paymentMethod: 'MANUAL_UPI',
      authorizedByMobileNumber: '9999999999',
      explicitStartDate: DateTime(2024, 1, 1),
    );
    final lapsed = (await access.currentState())!;
    expect(lapsed.isActive, isFalse);
    expect(lapsed.hasPaidPeriodEnded, isTrue);

    // Renewed: clean copies again.
    await repo.activate(
      companyId: TenantScope.companyId,
      plan: _quarterly,
      paymentReference: 'UTR13',
      paymentMethod: 'MANUAL_UPI',
      authorizedByMobileNumber: '9999999999',
      explicitStartDate: DateTime.now(),
    );
    final renewed = (await access.currentState())!;
    expect(renewed.isActive, isTrue);
    expect(renewed.hasPaidPeriodEnded, isFalse);
  });

  group('Refer & Earn', () {
    const yearly = SubscriptionPlanModel(
      id: 'PLAN_YEARLY',
      code: 'PLAN_YEARLY',
      name: 'Yearly',
      durationMonths: 12,
      price: 2499,
    );

    Future<void> seedReferrer({required String expiry}) async {
      await SubscriptionRepository.firestoreOverride!
          .collection('subscriptions')
          .doc('company-referrer')
          .set({
        'id': 'sub-referrer',
        'companyId': 'company-referrer',
        'companyCode': 'SW1325',
        'companyName': 'Sharma Storage',
        'ownerUid': 'uid-referrer',
        'status': 'ACTIVE',
        'planId': 'PLAN_YEARLY',
        'startDate': '2026-01-01T00:00:00.000',
        'expiryDate': expiry,
        'createdAt': '2026-01-01T00:00:00.000',
        'updatedAt': '2026-01-01T00:00:00.000',
      });
    }

    Future<Map<String, dynamic>> cloud(String companyId) async =>
        (await SubscriptionRepository.firestoreOverride!
                .collection('subscriptions')
                .doc(companyId)
                .get())
            .data()!;

    test('the code is saved once, in the SW form, never your own', () async {
      await repo.getOrCreateForCompany(TenantScope.companyId);

      await expectLater(
          repo.setReferredBy(TenantScope.companyId, 'abc'), throwsArgumentError);

      await repo.setReferredBy(TenantScope.companyId, 'sw 1325');
      expect((await cloud(TenantScope.companyId))['referredBy'], 'SW1325');

      await expectLater(
          repo.setReferredBy(TenantScope.companyId, 'SW1400'), throwsStateError);
    });

    test('activation gives nothing until the Super Admin verifies it',
        () async {
      final expiry = DateTime.now().add(const Duration(days: 40));
      await seedReferrer(expiry: expiry.toIso8601String());
      await repo.getOrCreateForCompany(TenantScope.companyId);
      await repo.setReferredBy(TenantScope.companyId, 'SW1325');

      await repo.activate(
        companyId: TenantScope.companyId,
        plan: yearly,
        paymentReference: 'UTR20',
        paymentMethod: 'MANUAL_UPI',
        authorizedByMobileNumber: '9999999999',
      );

      // App IDs run in sequence, so a made-up code can belong to a real
      // company: nothing is given on activation alone.
      expect(repo.lastReferralMessage, isEmpty);
      expect((await cloud('company-referrer'))['referralCount'], isNull);
      final waiting = await repo.readLive(TenantScope.companyId);
      expect(waiting.referralPending, isTrue);

      // Approved: the referrer's running plan moves out by a month.
      final message = await repo.giveReferralBonusNow(TenantScope.companyId);
      expect(message, contains('+1 month'));
      final referrer = await cloud('company-referrer');
      expect(DateTime.parse(referrer['expiryDate'] as String),
          DateTime(expiry.year, expiry.month + 1, expiry.day));
      expect(referrer['referralCount'], 1);
      expect((await repo.readLive(TenantScope.companyId)).referralPending,
          isFalse);

      // Once only.
      await expectLater(
          repo.giveReferralBonusNow(TenantScope.companyId), throwsStateError);
      await expectLater(
          repo.rejectReferral(TenantScope.companyId), throwsStateError);
    });

    test('a referral marked not genuine earns nothing', () async {
      await seedReferrer(expiry: '2024-01-01T00:00:00.000');
      await repo.getOrCreateForCompany(TenantScope.companyId);
      await repo.setReferredBy(TenantScope.companyId, 'SW1325');

      await repo.rejectReferral(TenantScope.companyId, reason: 'Unknown');

      final friend = await repo.readLive(TenantScope.companyId);
      expect(friend.referralRejected, isTrue);
      expect(friend.referralPending, isFalse);
      expect((await cloud('company-referrer'))['referralBonusDays'], isNull);
    });

    test('approved while the referrer has no plan: the month is kept',
        () async {
      await seedReferrer(expiry: '2024-01-01T00:00:00.000');
      await repo.getOrCreateForCompany(TenantScope.companyId);
      await repo.setReferredBy(TenantScope.companyId, 'SW1325');

      final message = await repo.giveReferralBonusNow(TenantScope.companyId);
      expect(message, contains('saved'));
      expect((await cloud('company-referrer'))['referralBonusDays'], 30);
    });

    test('no bonus while the App ID is on more than one company', () async {
      await seedReferrer(expiry: '2099-01-01T00:00:00.000');
      // An older record still carrying the plain form of the same ID.
      await SubscriptionRepository.firestoreOverride!
          .collection('subscriptions')
          .doc('company-duplicate')
          .set({'companyId': 'company-duplicate', 'companyCode': '1325'});
      await repo.getOrCreateForCompany(TenantScope.companyId);
      await repo.setReferredBy(TenantScope.companyId, 'SW1325');

      expect((await repo.findAllByCompanyCode('SW1325')).length, 2);
      await expectLater(
          repo.giveReferralBonusNow(TenantScope.companyId), throwsStateError);
      expect((await cloud('company-referrer'))['referralCount'], isNull);
    });

    test('saved bonus days are added to the next plan, then cleared',
        () async {
      await repo.getOrCreateForCompany(TenantScope.companyId);
      await SubscriptionRepository.firestoreOverride!
          .collection('subscriptions')
          .doc(TenantScope.companyId)
          .update({'referralBonusDays': 30});

      final activated = await repo.activate(
        companyId: TenantScope.companyId,
        plan: _quarterly,
        paymentReference: 'UTR22',
        paymentMethod: 'MANUAL_UPI',
        authorizedByMobileNumber: '9999999999',
        explicitStartDate: DateTime(2026, 9, 1),
      );

      // 30 November, plus 30 days.
      expect(DateTime.parse(activated.expiryDate!), DateTime(2026, 12, 30));
      expect((await cloud(TenantScope.companyId))['referralBonusDays'], 0);
      expect(repo.lastReferralMessage, contains('30 extra days'));
    });
  });

  test('the App ID is set once; only an older form moves to SW', () {
    expect(SubscriptionRepository.appIdChangeAllowed('', 'SW1325'), isTrue);
    expect(SubscriptionRepository.appIdChangeAllowed('1325', 'SW1325'), isTrue);
    expect(
        SubscriptionRepository.appIdChangeAllowed('DRS-1325', 'SW1325'), isTrue);
    expect(
        SubscriptionRepository.appIdChangeAllowed('SW1325', 'SW1326'), isFalse);
    expect(SubscriptionRepository.appIdChangeAllowed('1325', 'SW1326'), isFalse);
  });

  test('every PDF is counted on the server, subscribed or not', () async {
    await repo.getOrCreateForCompany(TenantScope.companyId);
    await repo.recordPdfGenerated(TenantScope.companyId, DocumentType.bill);
    await repo.recordPdfGenerated(TenantScope.companyId, DocumentType.bill);
    await repo.recordPdfGenerated(TenantScope.companyId, DocumentType.notice);

    final live = await repo.readLive(TenantScope.companyId);
    expect(live.pdfUsed, {DocumentType.bill: 2, DocumentType.notice: 1});
    expect(live.pdfTotal, 3);
    expect(live.pdfLastAt, isNotEmpty);
  });
}
