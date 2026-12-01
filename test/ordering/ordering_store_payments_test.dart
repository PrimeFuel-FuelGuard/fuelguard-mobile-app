import 'package:flutter_test/flutter_test.dart';
import 'package:fuelguard_mobile_app/iam/application/iam_store.dart';
import 'package:fuelguard_mobile_app/ordering/application/ordering_store.dart';
import 'package:fuelguard_mobile_app/shared/infrastructure/error_handling_enabled_base_type.dart';

import 'fake_ordering_api.dart';

void main() {
  late FakeOrderingApi api;
  late OrderingStore store;

  /// Crea el store con la sesión indicada; se libera en `tearDown`.
  void startAs(IamStore iam) {
    store = OrderingStore(api, iam);
  }

  setUp(() => api = FakeOrderingApi());

  tearDown(() => store.dispose());

  group('loadPayments', () {
    test('loads the payments of the buyer company', () async {
      api.companyPayments = [buyerPayment(id: 1), buyerPayment(id: 2)];
      startAs(await buyerIam());

      store.loadPayments();
      await settle();

      expect(api.companyPaymentCalls, [buyerCompanyId]);
      expect([for (final p in store.payments) p.id], [1, 2]);
      expect(store.error, isNull);
      expect(store.loading, isFalse);
    });

    test('is loading while the request is in flight', () async {
      startAs(await buyerIam());

      store.loadPayments();
      expect(store.loading, isTrue);

      await settle();
      expect(store.loading, isFalse);
    });

    test(
      'sets ordering.missing-organization when the buyer has no company',
      () async {
        startAs(await buyerIam(companyId: null));

        store.loadPayments();
        await settle();

        expect(store.error, 'ordering.missing-organization');
        expect(store.payments, isEmpty);
        expect(api.companyPaymentCalls, isEmpty);
      },
    );

    test(
      'sets ordering.missing-organization for a user that is not a buyer',
      () async {
        startAs(await providerIam());

        store.loadPayments();
        await settle();

        expect(store.error, 'ordering.missing-organization');
        expect(api.companyPaymentCalls, isEmpty);
      },
    );

    test('maps the HTTP status to an error key when the API fails', () async {
      api.companyPaymentsError = const ApiException('HTTP 500', status: 500);
      startAs(await buyerIam());

      store.loadPayments();
      await settle();

      expect(store.error, 'errors.server');
      expect(store.loading, isFalse);
    });

    test('clears the previous error after a successful reload', () async {
      api.companyPaymentsError = const ApiException('HTTP 403', status: 403);
      startAs(await buyerIam());
      store.loadPayments();
      await settle();
      expect(store.error, 'errors.http-403');

      api.companyPaymentsError = null;
      api.companyPayments = [buyerPayment()];
      store.loadPayments();
      await settle();

      expect(store.error, isNull);
      expect(store.payments.length, 1);
    });
  });
}
