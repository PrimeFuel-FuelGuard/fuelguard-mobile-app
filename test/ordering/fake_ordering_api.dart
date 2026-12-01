import 'dart:async';
import 'dart:convert';

import 'package:fuelguard_mobile_app/equipment/domain/model/equipment_entity.dart';
import 'package:fuelguard_mobile_app/iam/application/iam_store.dart';
import 'package:fuelguard_mobile_app/iam/domain/model/session_entity.dart';
import 'package:fuelguard_mobile_app/iam/infrastructure/iam_api.dart';
import 'package:fuelguard_mobile_app/ordering/domain/model/order_entity.dart';
import 'package:fuelguard_mobile_app/ordering/infrastructure/ordering_api.dart';
import 'package:fuelguard_mobile_app/shared/infrastructure/error_handling_enabled_base_type.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Identificadores de la sesión de prueba.
const buyerCompanyId = 4;
const providerCompanyId = 2;

/// API de IAM vacía: `IamStore` solo la usa al iniciar sesión, y estos tests no lo hacen.
class _UnusedIamApi implements IamApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Crea un `IamStore` real con la sesión restaurada desde `SharedPreferences` en memoria.
Future<IamStore> iamStoreWith({
  required List<String> roles,
  int? companyId,
  int? providerId,
}) async {
  final session = Session(
    id: 1,
    username: 'usuario-prueba',
    token: 'token-de-prueba',
    roles: roles,
    companyId: companyId,
    providerId: providerId,
  );
  SharedPreferences.setMockInitialValues({
    'fuelguard.session': jsonEncode(session.toJson()),
  });
  return IamStore(_UnusedIamApi(), await SharedPreferences.getInstance());
}

/// Comprador de la empresa [buyerCompanyId].
Future<IamStore> buyerIam({int? companyId = buyerCompanyId}) =>
    iamStoreWith(roles: const ['ROLE_BUYER'], companyId: companyId);

/// Distribuidor con identidad [providerCompanyId].
Future<IamStore> providerIam({int? providerId = providerCompanyId}) =>
    iamStoreWith(roles: const ['ROLE_PROVIDER'], providerId: providerId);

/// Pago del comprador con el formato de `payments.md` del backend.
Payment buyerPayment({
  int id = 9,
  int orderId = 30,
  int companyId = buyerCompanyId,
  double amount = 50.0,
  String status = PaymentStatus.pending,
  String paymentMethod = PaymentMethod.cash,
  String? transactionReference,
  String? paidAt,
}) => Payment(
  id: id,
  orderId: orderId,
  companyId: companyId,
  amount: amount,
  status: status,
  paymentMethod: paymentMethod,
  transactionReference: transactionReference,
  paidAt: paidAt,
);

/// Fila de la lista del distribuidor con el formato de `provider-payments.md`.
ProviderPayment providerPaymentRow({
  int id = 9,
  int orderId = 30,
  String status = PaymentStatus.pending,
}) => ProviderPayment(
  id: id,
  orderId: orderId,
  buyerCompanyId: buyerCompanyId,
  buyerName: 'Comprador SAC',
  amount: 200.0,
  currency: null,
  status: status,
  paymentMethod: PaymentMethod.bankTransfer,
  createdAt: '2026-10-02T12:00:00Z',
  updatedAt: '2026-10-02T12:00:00Z',
  paidAt: null,
);

/// Orden de la empresa compradora, por defecto pendiente de pago.
Order buyerOrder({
  int id = 30,
  int companyId = buyerCompanyId,
  double totalPrice = 50.0,
  String status = OrderStatus.pendingPayment,
}) => Order(
  id: id,
  requestId: null,
  companyId: companyId,
  providerId: providerCompanyId,
  fuelProductId: 1,
  equipmentId: null,
  requestedQuantity: 10,
  totalPrice: totalPrice,
  status: status,
  deliveryAddress: 'Planta Lima',
  scheduledDate: null,
);

/// API falsa de pedidos: implementa solo lo que usan los pagos y registra cada llamada.
class FakeOrderingApi implements OrderingApi {
  /// Respuesta de `GET /payments/company/{id}` y de `GET /payments/provider/{id}`.
  List<Payment> companyPayments = [];
  List<ProviderPayment> providerRows = [];

  /// Orden que devuelve `GET /fuel-orders/{id}` y pago de `GET /payments/order/{id}`.
  Order? orderRow;
  Payment? orderPayment;

  /// Errores que lanza cada operación, si se asignan.
  Object? companyPaymentsError;
  Object? providerPaymentsError;
  Object? refundError;
  Object? providerRefundError;
  Object? createPaymentError;
  Object? completePaymentError;

  /// Mientras exista, el reembolso del comprador queda esperando a que se complete.
  Completer<void>? refundGate;

  /// Llamadas recibidas.
  final companyPaymentCalls = <int>[];
  final providerPaymentCalls = <({int providerId, String? status})>[];
  final refundCalls = <int>[];
  final providerRefundCalls = <int>[];
  final createCalls =
      <({int orderId, int companyId, double amount, String method})>[];
  final completeCalls = <({int paymentId, String reference})>[];
  int orderCalls = 0;

  @override
  Future<List<Payment>> paymentsForCompany(int companyId) async {
    companyPaymentCalls.add(companyId);
    if (companyPaymentsError != null) throw companyPaymentsError!;
    return companyPayments;
  }

  @override
  Future<Payment> refundPayment(int id) async {
    refundCalls.add(id);
    await refundGate?.future;
    if (refundError != null) throw refundError!;
    return companyPayments
        .firstWhere((row) => row.id == id)
        .copyWith(status: PaymentStatus.refunded);
  }

  @override
  Future<Payment> refundProviderPayment(int id) async {
    providerRefundCalls.add(id);
    if (providerRefundError != null) throw providerRefundError!;
    return buyerPayment(id: id, status: PaymentStatus.refunded);
  }

  /// Como el backend, el filtro por estado lo aplica la API y no el store.
  @override
  Future<List<ProviderPayment>> providerPayments(
    int providerId, {
    String? status,
    String? from,
    String? to,
  }) async {
    providerPaymentCalls.add((providerId: providerId, status: status));
    if (providerPaymentsError != null) throw providerPaymentsError!;
    return [
      for (final row in providerRows)
        if (status == null || row.status == status) row,
    ];
  }

  @override
  Future<Order> order(int id) async {
    orderCalls++;
    return orderRow!;
  }

  /// El backend responde 404 sin cuerpo cuando la orden todavía no tiene pago.
  @override
  Future<Payment> paymentForOrder(int orderId) async =>
      orderPayment ?? (throw const ApiException('HTTP 404', status: 404));

  @override
  Future<IdName> buyerCompany(int id) async =>
      const IdName(id: buyerCompanyId, name: 'Comprador SAC');

  @override
  Future<Payment> createPayment(
    int orderId,
    int companyId,
    double amount,
    String paymentMethod,
  ) async {
    createCalls.add((
      orderId: orderId,
      companyId: companyId,
      amount: amount,
      method: paymentMethod,
    ));
    if (createPaymentError != null) throw createPaymentError!;
    return orderPayment = buyerPayment(
      orderId: orderId,
      companyId: companyId,
      amount: amount,
      paymentMethod: paymentMethod,
    );
  }

  /// Confirmar un pago deja la orden en `PAID`, según `payments.md`.
  @override
  Future<Payment> completePayment(int id, String transactionReference) async {
    completeCalls.add((paymentId: id, reference: transactionReference));
    if (completePaymentError != null) throw completePaymentError!;
    orderRow = orderRow?.copyWith(status: OrderStatus.paid);
    return orderPayment = (orderPayment ?? buyerPayment(id: id)).copyWith(
      status: PaymentStatus.completed,
      transactionReference: transactionReference,
      paidAt: '2026-10-02T12:05:00',
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Deja correr las operaciones asíncronas que el store lanza sin devolver un `Future`.
Future<void> settle() => Future<void>.delayed(Duration.zero);
