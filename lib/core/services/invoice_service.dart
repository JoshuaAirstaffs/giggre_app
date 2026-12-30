import 'package:cloud_firestore/cloud_firestore.dart';

/// Work invoice — proof a worker did a gig, created by the backend when the
/// worker taps Gig Complete and marked paid once payment is confirmed
/// (functions/src/invoices.ts). The app only reads it, lets the worker add a
/// note, and lets the host approve or dispute it (firestore.rules).
class WorkInvoice {
  final String id;
  final String number;
  final String status; // submitted | approved | disputed | paid | void
  final String gigId;
  final String gigCollection;
  final String gigType;
  final String gigTitle;
  final String? gsins;
  final String area;
  final String workerId;
  final String workerName;
  final String hostId;
  final String hostName;
  final String currencyCode;
  final String payType;
  final double? flatRate;
  final double? hourlyRate;
  final double? estimateHours;
  final double? hoursWorked;
  final double? hoursBilled;
  final bool capped;
  final double amount;
  final DateTime? acceptedAt;
  final DateTime? arrivedAt;
  final DateTime? workStartedAt;
  final DateTime? workCompletedAt;
  final bool hasDeliveryPhotos;
  final String workerNote;
  final String disputeReason;
  final DateTime? createdAt;
  final double? paidAmount;
  final String? paymentMethod;
  final String? paidBy;
  final String? adjustmentReason;
  final DateTime? paidAt;

  const WorkInvoice({
    required this.id,
    required this.number,
    required this.status,
    required this.gigId,
    required this.gigCollection,
    required this.gigType,
    required this.gigTitle,
    required this.gsins,
    required this.area,
    required this.workerId,
    required this.workerName,
    required this.hostId,
    required this.hostName,
    required this.currencyCode,
    required this.payType,
    required this.flatRate,
    required this.hourlyRate,
    required this.estimateHours,
    required this.hoursWorked,
    required this.hoursBilled,
    required this.capped,
    required this.amount,
    required this.acceptedAt,
    required this.arrivedAt,
    required this.workStartedAt,
    required this.workCompletedAt,
    required this.hasDeliveryPhotos,
    required this.workerNote,
    required this.disputeReason,
    required this.createdAt,
    required this.paidAmount,
    required this.paymentMethod,
    required this.paidBy,
    required this.adjustmentReason,
    required this.paidAt,
  });

  bool get isHourly => payType == 'hourly';
  bool get isPaid => status == 'paid';

  factory WorkInvoice.fromDoc(DocumentSnapshot<Map<String, dynamic>> doc) {
    final d = doc.data() ?? const {};
    double? n(String k) => (d[k] as num?)?.toDouble();
    DateTime? t(String k) => (d[k] as Timestamp?)?.toDate();
    String s(String k) => d[k] as String? ?? '';
    return WorkInvoice(
      id: doc.id,
      number: s('number'),
      status: s('status'),
      gigId: s('gigId'),
      gigCollection: s('gigCollection'),
      gigType: s('gigType'),
      gigTitle: s('gigTitle'),
      gsins: d['gsins'] as String?,
      area: s('area'),
      workerId: s('workerId'),
      workerName: s('workerName'),
      hostId: s('hostId'),
      hostName: s('hostName'),
      currencyCode: d['currencyCode'] as String? ?? 'USD',
      payType: d['payType'] as String? ?? 'flat',
      flatRate: n('flatRate'),
      hourlyRate: n('hourlyRate'),
      estimateHours: n('estimateHours'),
      hoursWorked: n('hoursWorked'),
      hoursBilled: n('hoursBilled'),
      capped: d['capped'] == true,
      amount: n('amount') ?? 0,
      acceptedAt: t('acceptedAt'),
      arrivedAt: t('arrivedAt'),
      workStartedAt: t('workStartedAt'),
      workCompletedAt: t('workCompletedAt'),
      hasDeliveryPhotos: d['hasDeliveryPhotos'] == true,
      workerNote: s('workerNote'),
      disputeReason: s('disputeReason'),
      createdAt: t('createdAt'),
      paidAmount: n('paidAmount'),
      paymentMethod: d['paymentMethod'] as String?,
      paidBy: d['paidBy'] as String?,
      adjustmentReason: d['adjustmentReason'] as String?,
      paidAt: t('paidAt'),
    );
  }
}

class InvoiceService {
  InvoiceService._();

  static CollectionReference<Map<String, dynamic>> get _col =>
      FirebaseFirestore.instance.collection('invoices');

  /// Same id the backend uses: one invoice per worker per gig.
  static String idFor(String gigCollection, String gigId, String workerId) =>
      '${gigCollection}_${gigId}_$workerId';

  /// Live invoice, or null until the backend has created it (it appears a
  /// moment after Gig Complete) / when this user can't read it.
  ///
  /// The rules only let the worker/host read an invoice that exists, so
  /// listening before the backend creates it fails with permission-denied,
  /// and Firestore ends that listener for good. That happens whenever the
  /// sheet opens right at completion (a delivery auto-completes, then shows
  /// the invoice at once). So a denied listen is retried every 2 s for about
  /// a minute; after that the stream errors and the sheet says so instead of
  /// spinning forever.
  static Stream<WorkInvoice?> watch(String invoiceId) async* {
    const retryEvery = Duration(seconds: 2);
    const maxRetries = 30;
    for (var attempt = 0; ; attempt++) {
      try {
        await for (final s in _col.doc(invoiceId).snapshots()) {
          yield s.exists ? WorkInvoice.fromDoc(s) : null;
        }
        return;
      } on FirebaseException catch (e) {
        if (e.code != 'permission-denied' || attempt >= maxRetries) rethrow;
        await Future<void>.delayed(retryEvery);
      }
    }
  }

  static Future<WorkInvoice?> fetch(String invoiceId) async {
    try {
      final s = await _col.doc(invoiceId).get();
      return s.exists ? WorkInvoice.fromDoc(s) : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> setWorkerNote(String invoiceId, String note) =>
      _col.doc(invoiceId).update({'workerNote': note.trim()});

  static Future<void> approve(String invoiceId) => _col.doc(invoiceId).update({
    'status': 'approved',
    'reviewedAt': FieldValue.serverTimestamp(),
  });

  static Future<void> dispute(String invoiceId, String reason) =>
      _col.doc(invoiceId).update({
        'status': 'disputed',
        'disputeReason': reason.trim(),
        'reviewedAt': FieldValue.serverTimestamp(),
      });
}
