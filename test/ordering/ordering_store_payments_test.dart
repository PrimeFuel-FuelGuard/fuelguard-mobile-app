import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fuelguard_mobile_app/iam/application/iam_store.dart';
import 'package:fuelguard_mobile_app/ordering/application/ordering_store.dart';
import 'package:fuelguard_mobile_app/ordering/domain/model/order_entity.dart';
import 'package:fuelguard_mobile_app/ordering/infrastructure/ordering_api.dart';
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

  /// Abre en el store el detalle de [order] (y su [payment], si ya existe) como lo hace la vista.
  Future<Order> openedOrder({
    Order? order,
    Payment? payment,
    IamStore? iam,
  }) async {
    final row = order ?? buyerOrder();
    api.orderRow = row;
    api.orderPayment = payment;
    startAs(iam ?? await buyerIam());
    store.openOrder(row.id);
    await settle();
    return row;
  }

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

  group('refundPayment', () {
    /// Deja a un comprador con [payments] ya cargados en el store.
    Future<void> loadedBuyer(List<Payment> payments) async {
      api.companyPayments = payments;
      startAs(await buyerIam());
      store.loadPayments();
      await settle();
    }

    test('refunds a completed payment and replaces it in the list', () async {
      final completed = buyerPayment(id: 9, status: PaymentStatus.completed);
      final other = buyerPayment(id: 10, status: PaymentStatus.completed);
      await loadedBuyer([completed, other]);

      store.refundPayment(completed);
      expect(store.refundingId, 9);

      await settle();

      expect(api.refundCalls, [9]);
      expect(store.payments[0].status, PaymentStatus.refunded);
      expect(store.payments[1].status, PaymentStatus.completed);
      expect(store.notice, 'payment-history.refund-success');
      expect(store.refundError, isEmpty);
      expect(store.refundingId, isNull);
    });

    test('does nothing when the payment is still pending', () async {
      final pending = buyerPayment(status: PaymentStatus.pending);
      await loadedBuyer([pending]);

      store.refundPayment(pending);
      await settle();

      expect(api.refundCalls, isEmpty);
      expect(store.refundingId, isNull);
    });

    test('does nothing when the payment is already refunded', () async {
      final refunded = buyerPayment(status: PaymentStatus.refunded);
      await loadedBuyer([refunded]);

      store.refundPayment(refunded);
      await settle();

      expect(api.refundCalls, isEmpty);
    });

    test('does nothing when the payment is not in the loaded list', () async {
      await loadedBuyer([buyerPayment(id: 9, status: PaymentStatus.completed)]);

      store.refundPayment(
        buyerPayment(id: 77, status: PaymentStatus.completed),
      );
      await settle();

      expect(api.refundCalls, isEmpty);
    });

    test('does nothing when the payment belongs to another company', () async {
      final foreign = buyerPayment(
        companyId: 99,
        status: PaymentStatus.completed,
      );
      await loadedBuyer([foreign]);

      store.refundPayment(foreign);
      await settle();

      expect(api.refundCalls, isEmpty);
      expect(store.refundingId, isNull);
    });

    test('does nothing for a user that is not a buyer', () async {
      startAs(await providerIam());

      store.refundPayment(buyerPayment(status: PaymentStatus.completed));
      await settle();

      expect(api.refundCalls, isEmpty);
    });

    test('does nothing while the payments are loading', () async {
      final completed = buyerPayment(status: PaymentStatus.completed);
      await loadedBuyer([completed]);

      store.loadPayments();
      store.refundPayment(completed);
      await settle();

      expect(api.refundCalls, isEmpty);
    });

    test('ignores a second refund while one is in progress', () async {
      final first = buyerPayment(id: 9, status: PaymentStatus.completed);
      final second = buyerPayment(id: 10, status: PaymentStatus.completed);
      await loadedBuyer([first, second]);
      api.refundGate = Completer<void>();

      store.refundPayment(first);
      store.refundPayment(second);
      await settle();

      expect(api.refundCalls, [9]);
      expect(store.refundingId, 9);

      api.refundGate!.complete();
      await settle();

      expect(store.refundingId, isNull);
      expect(store.payments[0].status, PaymentStatus.refunded);
      expect(store.payments[1].status, PaymentStatus.completed);
    });

    test(
      'does not reload the payments while a refund is in progress',
      () async {
        final completed = buyerPayment(status: PaymentStatus.completed);
        await loadedBuyer([completed]);
        api.refundGate = Completer<void>();

        store.refundPayment(completed);
        store.loadPayments();
        await settle();

        expect(api.companyPaymentCalls.length, 1);

        api.refundGate!.complete();
        await settle();
      },
    );

    test(
      'keeps the payment and maps the HTTP status when the API fails',
      () async {
        final completed = buyerPayment(status: PaymentStatus.completed);
        await loadedBuyer([completed]);
        api.refundError = const ApiException('HTTP 409', status: 409);

        store.refundPayment(completed);
        await settle();

        expect(store.refundError, 'errors.http-409');
        expect(store.payments.single.status, PaymentStatus.completed);
        expect(store.notice, isEmpty);
        expect(store.refundingId, isNull);
      },
    );

    test('uses errors.generic when the failure is not an API error', () async {
      final completed = buyerPayment(status: PaymentStatus.completed);
      await loadedBuyer([completed]);
      api.refundError = StateError('sin red');

      store.refundPayment(completed);
      await settle();

      expect(store.refundError, 'errors.generic');
      expect(store.refundingId, isNull);
    });

    test('clears the refund error when the payments are reloaded', () async {
      final completed = buyerPayment(status: PaymentStatus.completed);
      await loadedBuyer([completed]);
      api.refundError = const ApiException('HTTP 409', status: 409);
      store.refundPayment(completed);
      await settle();
      expect(store.refundError, isNotEmpty);

      store.loadPayments();
      await settle();

      expect(store.refundError, isEmpty);
    });
  });

  group('payOrder', () {
    test('sends the order, company, total and payment method', () async {
      final order = await openedOrder();

      store.payOrder(order, PaymentMethod.bankTransfer);
      expect(store.paying, isTrue);

      await settle();

      expect(api.createCalls, [
        (
          orderId: 30,
          companyId: buyerCompanyId,
          amount: 50.0,
          method: PaymentMethod.bankTransfer,
        ),
      ]);
      expect(store.payment?.status, PaymentStatus.pending);
      expect(store.payment?.paymentMethod, PaymentMethod.bankTransfer);
      expect(store.paying, isFalse);
      expect(store.paymentError, isEmpty);
    });

    for (final method in PaymentMethod.values) {
      test('accepts the payment method $method', () async {
        final order = await openedOrder();

        store.payOrder(order, method);
        await settle();

        expect(api.createCalls.single.method, method);
      });
    }

    test(
      'does nothing for a payment method that is not in the catalog',
      () async {
        final order = await openedOrder();

        store.payOrder(order, 'PAYPAL');
        await settle();

        expect(api.createCalls, isEmpty);
        expect(store.paying, isFalse);
      },
    );

    for (final total in [0.0, -5.0, double.nan, double.infinity]) {
      test('does nothing when the order total is $total', () async {
        final order = await openedOrder(order: buyerOrder(totalPrice: total));

        store.payOrder(order, PaymentMethod.cash);
        await settle();

        expect(api.createCalls, isEmpty);
      });
    }

    test('does nothing when the order is not pending payment', () async {
      final order = await openedOrder(
        order: buyerOrder(status: OrderStatus.confirmed),
      );

      store.payOrder(order, PaymentMethod.cash);
      await settle();

      expect(api.createCalls, isEmpty);
    });

    test('does nothing when the order belongs to another company', () async {
      final order = await openedOrder(order: buyerOrder(companyId: 99));

      store.payOrder(order, PaymentMethod.cash);
      await settle();

      expect(api.createCalls, isEmpty);
    });

    test('does nothing when the order is not the one loaded', () async {
      await openedOrder();

      store.payOrder(buyerOrder(id: 31), PaymentMethod.cash);
      await settle();

      expect(api.createCalls, isEmpty);
    });

    test('does nothing when the order already has a payment', () async {
      final order = await openedOrder(payment: buyerPayment());

      store.payOrder(order, PaymentMethod.cash);
      await settle();

      expect(api.createCalls, isEmpty);
    });

    test('does nothing for a user that is not a buyer', () async {
      final order = await openedOrder(iam: await providerIam());

      store.payOrder(order, PaymentMethod.cash);
      await settle();

      expect(api.createCalls, isEmpty);
    });

    test('ignores a second call while the payment is being created', () async {
      final order = await openedOrder();

      store.payOrder(order, PaymentMethod.cash);
      store.payOrder(order, PaymentMethod.cash);
      await settle();

      expect(api.createCalls.length, 1);
    });

    test('maps the HTTP status when the API fails', () async {
      api.createPaymentError = const ApiException('HTTP 409', status: 409);
      final order = await openedOrder();

      store.payOrder(order, PaymentMethod.cash);
      await settle();

      expect(store.paymentError, 'errors.http-409');
      expect(store.payment, isNull);
      expect(store.paying, isFalse);
    });

    test(
      'blocks a new attempt after a failure until the payment is read again',
      () async {
        api.createPaymentError = const ApiException('HTTP 409', status: 409);
        final order = await openedOrder();
        store.payOrder(order, PaymentMethod.cash);
        await settle();
        expect(store.paymentReadError, isTrue);

        api.createPaymentError = null;
        store.payOrder(order, PaymentMethod.cash);
        await settle();
        expect(api.createCalls.length, 1);

        store.retryPayment();
        await settle();
        expect(store.paymentReadError, isFalse);

        store.payOrder(store.order!, PaymentMethod.cash);
        await settle();
        expect(api.createCalls.length, 2);
        expect(store.payment, isNotNull);
      },
    );
  });

  group('completePayment', () {
    /// Orden pendiente de pago con su pago `PENDING` ya cargado.
    Future<void> orderWithPendingPayment() async {
      await openedOrder(payment: buyerPayment(id: 9));
    }

    test(
      'sends the payment id and the trimmed transaction reference',
      () async {
        await orderWithPendingPayment();

        store.completePayment(30, '  ref-1  ');
        expect(store.paying, isTrue);

        await settle();

        expect(api.completeCalls, [(paymentId: 9, reference: 'ref-1')]);
        expect(store.payment?.status, PaymentStatus.completed);
        expect(store.payment?.transactionReference, 'ref-1');
        expect(store.paying, isFalse);
        expect(store.paymentError, isEmpty);
      },
    );

    test('reloads the order, which the backend leaves as PAID', () async {
      await orderWithPendingPayment();
      expect(store.order?.status, OrderStatus.pendingPayment);

      store.completePayment(30, 'ref-1');
      await settle();

      expect(api.orderCalls, 2);
      expect(store.order?.status, OrderStatus.paid);
    });

    test('does nothing when the reference is blank', () async {
      await orderWithPendingPayment();

      store.completePayment(30, '   ');
      await settle();

      expect(api.completeCalls, isEmpty);
      expect(store.paying, isFalse);
    });

    test('does nothing when the order has no payment yet', () async {
      await openedOrder();

      store.completePayment(30, 'ref-1');
      await settle();

      expect(api.completeCalls, isEmpty);
    });

    test('does nothing when the payment is already completed', () async {
      await openedOrder(payment: buyerPayment(status: PaymentStatus.completed));

      store.completePayment(30, 'ref-1');
      await settle();

      expect(api.completeCalls, isEmpty);
    });

    test('does nothing for an order that is not the one open', () async {
      await orderWithPendingPayment();

      store.completePayment(31, 'ref-1');
      await settle();

      expect(api.completeCalls, isEmpty);
    });

    test(
      'keeps the payment pending and maps the status when the API fails',
      () async {
        api.completePaymentError = const ApiException('HTTP 404', status: 404);
        await orderWithPendingPayment();

        store.completePayment(30, 'ref-1');
        await settle();

        expect(store.paymentError, 'errors.http-404');
        expect(store.payment?.status, PaymentStatus.pending);
        expect(store.paying, isFalse);
        expect(api.orderCalls, 1);
      },
    );
  });

  group('provider payments', () {
    /// Deja a un distribuidor con [rows] cargadas, con el filtro de estado indicado.
    Future<void> loadedProvider(
      List<ProviderPayment> rows, {
      String status = '',
    }) async {
      api.providerRows = rows;
      startAs(await providerIam());
      store.loadProviderPayments(status: status);
      await settle();
    }

    group('loadProviderPayments', () {
      test('loads every payment of the provider without a filter', () async {
        await loadedProvider([
          providerPaymentRow(id: 1),
          providerPaymentRow(id: 2, status: PaymentStatus.completed),
        ]);

        expect(api.providerPaymentCalls, [
          (providerId: providerCompanyId, status: null),
        ]);
        expect([for (final p in store.providerPayments) p.id], [1, 2]);
        expect(store.error, isNull);
      });

      test('sends the status filter to the API', () async {
        await loadedProvider([
          providerPaymentRow(id: 1),
          providerPaymentRow(id: 2, status: PaymentStatus.completed),
        ], status: PaymentStatus.completed);

        expect(api.providerPaymentCalls.single.status, PaymentStatus.completed);
        expect([for (final p in store.providerPayments) p.id], [2]);
      });

      test('treats an empty filter as no filter', () async {
        await loadedProvider([providerPaymentRow()], status: '');

        expect(api.providerPaymentCalls.single.status, isNull);
      });

      test('sets errors.http-403 when the user has no provider id', () async {
        startAs(await providerIam(providerId: null));

        store.loadProviderPayments();
        await settle();

        expect(store.error, 'errors.http-403');
        expect(store.providerPayments, isEmpty);
        expect(api.providerPaymentCalls, isEmpty);
      });

      test('maps the HTTP status when the API fails', () async {
        api.providerPaymentsError = const ApiException('HTTP 500', status: 500);
        startAs(await providerIam());

        store.loadProviderPayments();
        await settle();

        expect(store.error, 'errors.server');
        expect(store.loading, isFalse);
      });
    });

    group('completeProviderPayment', () {
      test(
        'sends the payment id and the trimmed reference, then reloads',
        () async {
          final row = providerPaymentRow(id: 9);
          await loadedProvider([row], status: PaymentStatus.pending);
          api.providerRows = [
            providerPaymentRow(id: 9, status: PaymentStatus.completed),
          ];

          store.completeProviderPayment(row, '  ref-9  ');
          expect(store.busyProviderPaymentId, 9);

          await settle();

          expect(api.completeCalls, [(paymentId: 9, reference: 'ref-9')]);
          expect(api.providerPaymentCalls.length, 2);
          expect(api.providerPaymentCalls.last.status, PaymentStatus.pending);
          expect(store.providerPayments, isEmpty);
          expect(store.notice, 'provider-payments.complete-success');
          expect(store.providerActionError, isEmpty);
          expect(store.busyProviderPaymentId, isNull);
        },
      );

      test('does nothing when the reference is blank', () async {
        final row = providerPaymentRow();
        await loadedProvider([row]);

        store.completeProviderPayment(row, '   ');
        await settle();

        expect(api.completeCalls, isEmpty);
        expect(store.busyProviderPaymentId, isNull);
      });

      test('does nothing when the payment is not pending', () async {
        final row = providerPaymentRow(status: PaymentStatus.completed);
        await loadedProvider([row]);

        store.completeProviderPayment(row, 'ref-9');
        await settle();

        expect(api.completeCalls, isEmpty);
      });

      test('ignores a second action while one is in progress', () async {
        final first = providerPaymentRow(id: 9);
        final second = providerPaymentRow(id: 10);
        await loadedProvider([first, second]);

        store.completeProviderPayment(first, 'ref-9');
        store.completeProviderPayment(second, 'ref-10');
        await settle();

        expect(api.completeCalls, [(paymentId: 9, reference: 'ref-9')]);
      });

      test('keeps the list and maps the status when the API fails', () async {
        api.completePaymentError = const ApiException('HTTP 404', status: 404);
        final row = providerPaymentRow();
        await loadedProvider([row]);

        store.completeProviderPayment(row, 'ref-9');
        await settle();

        expect(store.providerActionError, 'errors.http-404');
        expect(store.notice, isEmpty);
        expect(store.busyProviderPaymentId, isNull);
        expect(api.providerPaymentCalls.length, 1);
      });

      test(
        'does not use the refund conflict key for a failed completion',
        () async {
          api.completePaymentError = const ApiException(
            'HTTP 409',
            status: 409,
            body: {'code': 'PAYMENT_CONFLICT'},
          );
          final row = providerPaymentRow();
          await loadedProvider([row]);

          store.completeProviderPayment(row, 'ref-9');
          await settle();

          expect(store.providerActionError, 'errors.http-409');
        },
      );

      test(
        'uses provider-payments.action-error for a non API failure',
        () async {
          api.completePaymentError = StateError('sin red');
          final row = providerPaymentRow();
          await loadedProvider([row]);

          store.completeProviderPayment(row, 'ref-9');
          await settle();

          expect(store.providerActionError, 'provider-payments.action-error');
        },
      );
    });

    group('refundProviderPayment', () {
      test('refunds a completed payment, then reloads the list', () async {
        final row = providerPaymentRow(id: 9, status: PaymentStatus.completed);
        await loadedProvider([row]);

        store.refundProviderPayment(row);
        expect(store.busyProviderPaymentId, 9);

        await settle();

        expect(api.providerRefundCalls, [9]);
        expect(api.refundCalls, isEmpty);
        expect(api.providerPaymentCalls.length, 2);
        expect(store.notice, 'provider-payments.refund-success');
        expect(store.providerActionError, isEmpty);
        expect(store.busyProviderPaymentId, isNull);
      });

      test('does nothing when the payment is pending', () async {
        final row = providerPaymentRow(status: PaymentStatus.pending);
        await loadedProvider([row]);

        store.refundProviderPayment(row);
        await settle();

        expect(api.providerRefundCalls, isEmpty);
      });

      test('does nothing when the payment is already refunded', () async {
        final row = providerPaymentRow(status: PaymentStatus.refunded);
        await loadedProvider([row]);

        store.refundProviderPayment(row);
        await settle();

        expect(api.providerRefundCalls, isEmpty);
      });

      test('ignores a second action while one is in progress', () async {
        final first = providerPaymentRow(
          id: 9,
          status: PaymentStatus.completed,
        );
        final second = providerPaymentRow(
          id: 10,
          status: PaymentStatus.completed,
        );
        await loadedProvider([first, second]);

        store.refundProviderPayment(first);
        store.refundProviderPayment(second);
        await settle();

        expect(api.providerRefundCalls, [9]);
      });

      test(
        'shows the refund conflict key for a PAYMENT_CONFLICT error',
        () async {
          api.providerRefundError = const ApiException(
            'HTTP 409',
            status: 409,
            body: {'code': 'PAYMENT_CONFLICT'},
          );
          final row = providerPaymentRow(status: PaymentStatus.completed);
          await loadedProvider([row]);

          store.refundProviderPayment(row);
          await settle();

          expect(
            store.providerActionError,
            'provider-payments.refund-conflict',
          );
          expect(store.notice, isEmpty);
          expect(store.busyProviderPaymentId, isNull);
        },
      );

      test('maps the HTTP status for any other failure', () async {
        api.providerRefundError = const ApiException('HTTP 409', status: 409);
        final row = providerPaymentRow(status: PaymentStatus.completed);
        await loadedProvider([row]);

        store.refundProviderPayment(row);
        await settle();

        expect(store.providerActionError, 'errors.http-409');
      });
    });
  });
}
