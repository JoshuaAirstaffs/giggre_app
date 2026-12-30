import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:giggre_app/features/vehicle/vehicle_info.dart';
import 'dart:convert';
import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../../../../core/widgets/skeleton.dart';
import 'gig_images_picker.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:flutter_polyline_points/flutter_polyline_points.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart' as ll;
import 'package:provider/provider.dart';
import '../../../../core/providers/current_user_provider.dart';
import '../../../../core/services/gms_availability.dart';
import '../../../gig_shared/route_pins.dart';
import '../../../gig_shared/delivery_payment.dart';
import '../../../gig_shared/gig_description_block.dart';
import '../../../gig_shared/pet_care.dart';
import '../../../../core/widgets/payment_confirm_modal.dart';
import 'delivery_photos_card.dart';
import 'package:giggre_app/features/call/call_user_action.dart';
import 'package:giggre_app/features/chat/gig_chat_action.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/map_style.dart';
import '../../../../core/utils/cancellation_request.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/gig_route.dart';
import '../../../../core/utils/gig_area.dart';
import '../../../../core/utils/worker_active_gig.dart';
import '../../models/gig_template_model.dart';
import '../../models/worker_slot_model.dart';
import '../../services/quick_gig_matching_service.dart';
import '../post_offered_gig_screen.dart';
import '../post_open_gig_screen.dart';
import '../../edit_gig.dart';
import '../post_quick_gig_screen.dart';
import 'host_payment_code_sheet.dart';
import 'payment_selection_sheet.dart';
import '../../../../core/services/invoice_service.dart';
import '../../../gig_shared/invoice_widgets.dart';
import 'quick_gig_search_sheet.dart';
import '../../../../core/widgets/gig_completion_celebration.dart';
import '../../../../core/models/rating_summary.dart';
import '../../../../core/services/rating_service.dart';
import '../../../../core/widgets/rating_dialog.dart';
import '../../../gig_shared/active_gig_theme.dart';
import '../../../gig_shared/active_gig_step.dart';
import '../../../gig_shared/active_gig_widgets.dart';
import '../../../gig_shared/post_gig_actions.dart';
import '../../../gig_shared/user_profile_screen.dart';
import '../../../tutorial/widgets/tutorial_anchor.dart';
import '../../../../core/services/gig_location_privacy.dart';
import '../../../gig_shared/location_request_widgets.dart';
import '../../../../core/services/batch_reads.dart';

String _generatePaymentCode() {
  final r = Random();
  return List.generate(6, (_) => r.nextInt(10)).join();
}

// ─────────────────────────────────────────────────────────────────────────────
//  Gig Detail Sheet  –  shown when host taps a gig card
//  Displays live task details + map tracking of the assigned worker (if any)
// ─────────────────────────────────────────────────────────────────────────────
class GigDetailSheet extends StatefulWidget {
  final String gigId;
  final String gigType; // 'quick' | 'open' | 'offered'

  const GigDetailSheet({super.key, required this.gigId, required this.gigType});

  @override
  State<GigDetailSheet> createState() => _GigDetailSheetState();
}

class _GigDetailSheetState extends State<GigDetailSheet> {
  Map<String, dynamic>? _data;
  /// What the host wrote about the job, shown on every layout of this sheet.
  String get _description => (_data?['description'] as String? ?? '').trim();
  PetInfo? get _petInfo => PetInfo.fromData(_data);

  Widget _petBlock(bool isDark) => PetInfoSummary(
        info: _petInfo!,
        labelStyle: TextStyle(
          fontSize: 10.5,
          letterSpacing: 0.8,
          fontWeight: FontWeight.w700,
          color: activeGigTextMuted(isDark),
        ),
        textColor: activeGigTextSecondary(isDark),
        mutedColor: activeGigTextMuted(isDark),
      );
  StreamSubscription? _gigSub;
  // The public gig doc only has a ~1 km location and the area; the host
  // also reads the exact one (core/services/gig_location_privacy.dart) and
  // [_data] is the two laid together.
  Map<String, dynamic>? _publicData;
  Map<String, dynamic>? _exact;
  StreamSubscription? _exactSub;
  bool _cancelledHandled = false;
  // Firestore's snapshots() always fires once immediately with the current
  // doc state — without this, opening a gig that's already cancelled looks
  // identical to watching it become cancelled live, and the sheet would
  // auto-close with a snackbar before the host ever sees the details.
  bool _isFirstSnapshot = true;
  // Loaded once for the "favorite this worker" toggle shown on completed
  // gigs — mirrors the same users/{hostId}.favoriteWorkerIds field the
  // Profile > Gig History sheet reads/writes (gig_host_profile_screen.dart).
  Set<String> _favoriteWorkerIds = {};

  // Draggable bottom sheet (single-worker active map underneath) — dragged
  // down to _sheetMin reveals the map full-screen; the floating arrow-up
  // button then animates it back to _sheetInitial.
  final _sheetController = DraggableScrollableController();
  bool _sheetCollapsed = false;
  static const _sheetMin = 0.14;
  static const _sheetInitial = 0.55;

  // Which worker's pin/route is highlighted on the multi-worker map-at-top
  // layout — shared between the full-bleed map and _MultiWorkerSection's
  // worker cards (tapping a card here selects the same worker on the map).
  String? _selectedMultiWorkerId;

  void _toggleMultiWorkerSelection(String id) {
    setState(
      () => _selectedMultiWorkerId = _selectedMultiWorkerId == id ? null : id,
    );
  }

  String get _collection {
    switch (widget.gigType) {
      case 'open':
        return 'open_gigs';
      case 'offered':
        return 'offered_gigs';
      default:
        return 'quick_gigs';
    }
  }

  static const _activeStatuses = [
    'scanning',
    'in_progress',
    'navigating',
    'arrived',
    'working',
    'task_complete',
    'payment',
    'cancellation_requested',
  ];

  @override
  void initState() {
    super.initState();
    _gigSub = FirebaseFirestore.instance
        .collection(_collection)
        .doc(widget.gigId)
        .snapshots()
        .listen((snap) {
          if (!mounted || !snap.exists) return;
          final data = snap.data()!;
          final wasFirstSnapshot = _isFirstSnapshot;
          _isFirstSnapshot = false;
          _publicData = data;
          setState(() => _data = GigLocationPrivacy.overlay(data, _exact));

          if (!wasFirstSnapshot &&
              data['status'] == 'cancelled' &&
              !_cancelledHandled) {
            _cancelledHandled = true;
            final reasons = data['cancellation_reason'] as List?;
            final lastReason = reasons != null && reasons.isNotEmpty
                ? reasons.last as Map<String, dynamic>?
                : null;
            final isSystemAutoCancel = lastReason?['requestedBy'] == 'system';
            final isWorkerCancelled = lastReason?['requestedBy'] == 'worker';
            final workerName =
                data['assignedWorkerName'] as String? ??
                data['workerName'] as String? ??
                'Worker';
            final title = data['title'] as String? ?? 'Gig';
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    isSystemAutoCancel
                        ? 'This gig was auto-cancelled — no worker was selected before the scheduled time.'
                        // Same message whether admin approved it or it timed
                        // out into auto-approval — only who requested it matters.
                        : isWorkerCancelled
                        ? '$workerName cancelled their application from "$title"'
                        : 'Gig cancellation has been approved by admin.',
                  ),
                  backgroundColor: Colors.redAccent,
                  behavior: SnackBarBehavior.floating,
                ),
              );
              Navigator.pop(context);
            });
            return;
          }
        }, onError: (e) => debugPrint('[GigDetailSheet] gig stream error: $e'));
    _exactSub = GigLocationPrivacy.exactStream(_collection, widget.gigId)
        .listen((exact) {
          if (!mounted) return;
          _exact = exact;
          final pub = _publicData;
          if (pub != null) {
            setState(() => _data = GigLocationPrivacy.overlay(pub, exact));
          }
        });
    _loadFavoriteWorkerIds();
    _sheetController.addListener(_onSheetSizeChanged);
  }

  void _onSheetSizeChanged() {
    if (!_sheetController.isAttached) return;
    final collapsed = _sheetController.size <= _sheetMin + 0.02;
    if (collapsed != _sheetCollapsed) {
      setState(() => _sheetCollapsed = collapsed);
    }
  }

  void _toggleSheet() {
    _sheetController.animateTo(
      _sheetCollapsed ? _sheetInitial : _sheetMin,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void dispose() {
    _gigSub?.cancel();
    _exactSub?.cancel();
    _sheetController.dispose();
    super.dispose();
  }

  Future<void> _loadFavoriteWorkerIds() async {
    final hostId = FirebaseAuth.instance.currentUser?.uid;
    if (hostId == null) return;
    final doc = await FirebaseFirestore.instance
        .collection('users')
        .doc(hostId)
        .get();
    if (!mounted) return;
    final list =
        (doc.data()?['favoriteWorkerIds'] as List?)
            ?.map((e) => e.toString())
            .toList() ??
        [];
    setState(() => _favoriteWorkerIds = list.toSet());
  }

  Future<void> _toggleFavoriteWorker(String workerId) async {
    final hostId = FirebaseAuth.instance.currentUser?.uid;
    if (hostId == null || workerId.isEmpty) return;
    final isFav = _favoriteWorkerIds.contains(workerId);
    setState(() {
      if (isFav) {
        _favoriteWorkerIds.remove(workerId);
      } else {
        _favoriteWorkerIds.add(workerId);
      }
    });
    await FirebaseFirestore.instance.collection('users').doc(hostId).set({
      'favoriteWorkerIds': isFav
          ? FieldValue.arrayRemove([workerId])
          : FieldValue.arrayUnion([workerId]),
    }, SetOptions(merge: true));
  }

  void _openFullScreenTrackingMap(
    BuildContext context, {
    required LatLng gigLocation,
  }) {
    Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (ctx) => Scaffold(
          backgroundColor: Colors.black,
          body: SafeArea(
            child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
              // Own live stream so the map keeps tracking the worker while
              // full screen, instead of a one-time snapshot from the sheet.
              stream: FirebaseFirestore.instance
                  .collection(_collection)
                  .doc(widget.gigId)
                  .snapshots(),
              builder: (context, snap) {
                final liveData = snap.data?.data();
                final workerGeo = liveData?['workerLocation'] as GeoPoint?;
                final liveWorkerLocation = workerGeo != null
                    ? LatLng(workerGeo.latitude, workerGeo.longitude)
                    : null;
                final liveWorkerName =
                    liveData?['assignedWorkerName'] as String? ??
                    liveData?['workerName'] as String? ??
                    'Worker';
                final liveWorkerId =
                    liveData?['assignedWorkerId'] as String? ??
                    liveData?['workerId'] as String?;
                return Stack(
                  children: [
                    Positioned.fill(
                      child: _GigTrackingMap(
                        gigLocation: gigLocation,
                        dropoffLocation: _dropoffLatLng(liveData),
                        toDropoff: _onDeliveryLeg(liveData),
                        workerLocation: liveWorkerLocation,
                        workerId: (liveWorkerId?.isNotEmpty ?? false)
                            ? liveWorkerId
                            : null,
                        workerName: liveWorkerName,
                      ),
                    ),
                    Positioned(
                      top: 12,
                      left: 12,
                      child: _MapRoundButton(
                        icon: Icons.close_rounded,
                        onTap: () => Navigator.of(ctx).pop(),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _dispatchGig() async {
    final data = _data;
    if (data == null || widget.gigType != 'quick') return;
    final location = data['location'] as GeoPoint?;
    if (location == null) return;

    // Navigate to the search sheet BEFORE touching Firestore. This sheet has
    // its own live .snapshots() listener on the same doc, so writing the new
    // status first would let it redraw showing "scanning" while still the
    // mounted, visible route — a flicker of the old sheet's content, not a
    // transition-animation issue. Removing this route first (no exit
    // animation, since the new sheet already covers it) makes the swap
    // atomic from the user's perspective; the write can safely happen after.
    final navigator = Navigator.of(context);
    final myRoute = ModalRoute.of(context);
    QuickGigSearchSheet.show(
      context: navigator.context,
      gigId: widget.gigId,
      gigLocation: location,
      onDone: navigator.pop,
    );
    if (myRoute != null) navigator.removeRoute(myRoute);

    await FirebaseFirestore.instance
        .collection('quick_gigs')
        .doc(widget.gigId)
        .update({
          'status': 'scanning',
          'assignedWorkerId': null,
          'assignedWorkerName': null,
          'searchStartedAt': FieldValue.serverTimestamp(),
          'exclusionList': [],
        });

    QuickGigMatchingService.startAutoSearch(
      gigId: widget.gigId,
      gigLocation: location,
    );
  }

  Future<void> _requestCancellation() async {
    final controller = TextEditingController();
    bool submitted = false;

    // An Open Gig with no worker assigned yet has nothing for admin to
    // adjudicate between host and worker — cancel it immediately instead
    // of routing through the cancellation_requested/admin-review flow.
    final data = _data;
    final workerId =
        data?['assignedWorkerId'] as String? ?? data?['workerId'] as String?;
    final filledSlotCount = (data?['filledSlotCount'] as num?)?.toInt() ?? 0;
    final noWorkerYet =
        widget.gigType == 'open' &&
        (workerId == null || workerId.isEmpty) &&
        filledSlotCount == 0;

    try {
      submitted =
          await showDialog<bool>(
            context: context,
            barrierDismissible: false,
            builder: (_) => _CancelReasonDialog(
              controller: controller,
              immediate: noWorkerYet,
            ),
          ) ??
          false;
      if (!submitted || !mounted) return;
      final reason = controller.text.trim();
      if (reason.isEmpty) return;

      if (noWorkerYet) {
        // Set before the write — the doc's own snapshot listener (above)
        // would otherwise race this and show its "approved by admin" copy.
        _cancelledHandled = true;
        await FirebaseFirestore.instance
            .collection(_collection)
            .doc(widget.gigId)
            .update({
              'cancellation_reason': FieldValue.arrayUnion([
                {'reason': reason, 'approved': true, 'requestedBy': 'host'},
              ]),
              'cancelledAt': FieldValue.serverTimestamp(),
              'status': 'cancelled',
            });
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Gig cancelled.'),
              backgroundColor: Colors.redAccent,
            ),
          );
          Navigator.pop(context);
        }
        return;
      }

      // Fans out to each active worker's own slot doc as well as the gig —
      // on a multi-worker gig the slot doc is the only thing the worker's
      // screen listens to, and admin reviews one slot at a time.
      final flagged = await requestHostCancellationForGig(
        gigCollection: _collection,
        gigId: widget.gigId,
        gigStatus: _data?['status'] as String? ?? 'working',
        reason: reason,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              flagged > 1
                  ? 'Cancellation requested for $flagged workers. Pending admin review.'
                  : 'Cancellation request submitted. Pending admin review.',
            ),
            backgroundColor: Colors.orange,
          ),
        );
        Navigator.pop(context);
      }
    } finally {
      controller.dispose();
    }
  }

  // Open/Offered gigs only, and only while nobody is committed yet (see
  // canEditGig). Reuses the post screens in edit mode; saving re-checks the
  // same condition in a transaction, and this sheet's live listener shows
  // the new details.
  void _editGig() {
    final data = _data;
    if (data == null || !canEditGig(widget.gigType, data)) return;
    final hostName = data['hostName'] as String? ?? '';
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => widget.gigType == 'open'
            ? PostOpenGigScreen(
                hostName: hostName,
                editGigId: widget.gigId,
                editData: Map<String, dynamic>.from(data),
              )
            : PostOfferedGigScreen(
                hostName: hostName,
                editGigId: widget.gigId,
                editData: Map<String, dynamic>.from(data),
              ),
      ),
    );
  }

  // Reuses everything about a completed/cancelled/no_worker gig except its
  // schedule — the whole point of reposting is picking a fresh date/time,
  // which none of the three PostXGigScreens ever populate from a template.
  void _postAgain() {
    final data = _data;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (data == null || uid == null) return;
    final hostName = data['hostName'] as String? ?? '';

    final template = GigTemplateModel.fromGigData(
      data,
      hostId: uid,
      gigType: widget.gigType,
    );

    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => switch (widget.gigType) {
          'open' => PostOpenGigScreen(hostName: hostName, template: template),
          'offered' => PostOfferedGigScreen(
            hostName: hostName,
            template: template,
          ),
          _ => PostQuickGigScreen(hostName: hostName, template: template),
        },
      ),
    );
  }

  /// Receiver-pays delivery: the host approves the delivery from anywhere
  /// (status 'payment' + paymentInitiatedAt, which is what awards the
  /// worker's Gig Points) without a payment code. The worker then taps
  /// "Cash received" once the receiver pays them (working_ui.dart).
  Future<void> _confirmReceiverPaysDelivery({
    required DocumentReference<Map<String, dynamic>> ref,
    required String? workerId,
    required String workerName,
    required double amount,
    required String currencyCode,
    required DeliveryPayment payment,
    String? slotWorkerId,
    bool popWhenDone = true,
  }) async {
    final money = CurrencyFormatter.format(amount, currencyCode);
    final ok = await showConfirmDeliveryModal(
      context,
      payerName: payment.payerLabel,
      workerName: workerName,
      amountText: money,
    );
    if (ok != true || !mounted) return;
    try {
      await Future.wait([
        ref.update({
          'status': 'payment',
          'paymentMethod': 'cash',
          'paidBy': 'receiver',
          'paymentInitiatedAt': FieldValue.serverTimestamp(),
          'finalAmount': amount,
        }),
        if (workerId != null && workerId.isNotEmpty)
          FirebaseFirestore.instance.collection('users').doc(workerId).update({'slot': 'AVAILABLE'}),
      ]);
    } catch (e) {
      debugPrint('[GigDetailSheet] confirm receiver-pays delivery failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't confirm the delivery. Please try again.")),
        );
      }
      return;
    }
    if (!mounted) return;

    // The host's part ends here (the receiver pays the worker directly), so
    // this is the host's one chance to rate — same as after a payment code.
    await GigCompletionCelebration.show(
      context: context,
      title: 'Delivery Confirmed!',
      subtitle: '${payment.payerLabel} pays $workerName $money in cash.',
      icon: Icons.emoji_events_rounded,
      accentColor: kAmber,
    );
    if (!mounted) return;
    if (workerId != null && workerId.isNotEmpty) {
      await RatingDialog.show(
        context: context,
        rateeId: workerId,
        rateeName: workerName,
        rateeRole: RateeRole.worker,
        gigId: widget.gigId,
        gigCollection: _collection,
        gigTitle: _data?['title'] as String? ?? 'Gig',
        slotWorkerId: slotWorkerId,
      );
    }
    if (popWhenDone && mounted) Navigator.pop(context);
  }

  /// Shows the worker's invoice before paying. proceed=false when the host
  /// disputes or closes it; amount is the invoice total once approved (null
  /// for older gigs without an invoice, which keep the old amount).
  Future<({bool proceed, double? amount})> _reviewWorkInvoice(
    String? workerId,
  ) async {
    if (workerId == null) return (proceed: true, amount: null);
    final id = InvoiceService.idFor(_collection, widget.gigId, workerId);
    final decision = await reviewInvoiceBeforePaying(context, invoiceId: id);
    switch (decision) {
      case InvoiceDecision.approved:
        final inv = await InvoiceService.fetch(id);
        return (proceed: true, amount: inv?.amount);
      case InvoiceDecision.noInvoice:
        return (proceed: true, amount: null);
      case InvoiceDecision.disputed:
      case null:
        return (proceed: false, amount: null);
    }
  }

  Future<void> _confirmCompleted() async {
    final data = _data;
    if (data == null) return;
    final db = FirebaseFirestore.instance;
    final workerId =
        data['workerId'] as String? ?? data['assignedWorkerId'] as String?;
    final workerName =
        data['assignedWorkerName'] as String? ??
        data['workerName'] as String? ??
        'Worker';
    final title = data['title'] as String? ?? 'Gig';
    final budget = (data['budget'] as num?)?.toDouble() ?? 0;
    final currencyCode = (data['currencyCode'] as String?) ?? 'USD';
    final payType = data['payType'] as String? ?? 'flat';
    final hourlyRate = (data['hourlyRate'] as num?)?.toDouble();
    final durationSeconds = (data['durationSeconds'] as num?)?.toInt();
    // What the worker is actually paid — for a flat gig this is just the
    // posted budget; for an hourly gig it's rate * real tracked duration
    // (rounded to the nearest minute), not the posting-time estimate.
    final payableAmount =
        (payType == 'hourly' && hourlyRate != null && durationSeconds != null)
        ? hourlyPayAmount(hourlyRate, durationSeconds)
        : budget;

    // Work invoice: the host reviews the worker's proof first. Approving
    // makes the invoice amount the default payment; a dispute stops here.
    final review = await _reviewWorkInvoice(workerId);
    if (!review.proceed || !mounted) return;
    final payAmount = review.amount ?? payableAmount;

    // Receiver pays on delivery: no code — the host just confirms the
    // delivery; the worker then confirms the receiver's cash themselves.
    final delivery = DeliveryPayment.fromData(data);
    if (GigDropoff.fromData(data) != null && delivery.receiverPays) {
      await _confirmReceiverPaysDelivery(
        ref: db.collection(_collection).doc(widget.gigId),
        workerId: workerId,
        workerName: workerName,
        amount: payAmount,
        currencyCode: currencyCode,
        payment: delivery,
      );
      return;
    }

    String? paymentCode;
    final confirmation = await PaymentSelectionSheet.show(
      context: context,
      gigTitle: title,
      budget: payAmount,
      currencyCode: currencyCode,
      onConfirm: (paymentMethod, amount, adjustmentReason) async {
        paymentCode = _generatePaymentCode();
        await Future.wait([
          db.collection(_collection).doc(widget.gigId).update({
            'status': 'payment',
            'paymentMethod': paymentMethod,
            'paymentCode': paymentCode,
            'paymentInitiatedAt': FieldValue.serverTimestamp(),
            // Written unconditionally — this is what the worker's own
            // payment-confirm screen actually pays out, since it has no
            // other way to know the hourly-computed (or adjusted) amount;
            // it never sees this host-side `payableAmount` calculation.
            'finalAmount': amount,
            if (amount != payAmount) 'adjustedAmount': amount,
            if (adjustmentReason != null)
              'amountAdjustmentReason': adjustmentReason,
          }),
          if (workerId != null && workerId.isNotEmpty)
            db.collection('users').doc(workerId).update({'slot': 'AVAILABLE'}),
        ]);
      },
    );
    if (!mounted || confirmation == null || paymentCode == null) return;

    final workerConfirmed = await HostPaymentCodeSheet.show(
      context: context,
      gigId: widget.gigId,
      gigCollection: _collection,
      paymentCode: paymentCode!,
      budget: confirmation.amount,
      currencyCode: currencyCode,
      workerName: workerName,
      workerId: workerId ?? '',
    );
    if (!mounted || !workerConfirmed) return;

    await GigCompletionCelebration.show(
      context: context,
      title: 'Gig Complete!',
      subtitle: 'Payment confirmed — nice work getting this one done!',
      icon: Icons.emoji_events_rounded,
      accentColor: kAmber,
    );
    if (!mounted) return;

    if (workerId != null && workerId.isNotEmpty) {
      await RatingDialog.show(
        context: context,
        rateeId: workerId,
        rateeName: workerName,
        rateeRole: RateeRole.worker,
        gigId: widget.gigId,
        gigCollection: _collection,
        gigTitle: _data?['title'] as String? ?? 'Gig',
      );
    }
    if (mounted) Navigator.pop(context);
  }

  // Re-shows the payment code/QR sheet using the code already generated and
  // saved to Firestore — for when the host accidentally backed out of
  // _confirmCompleted's HostPaymentCodeSheet (status is already 'payment' by
  // that point, so there's no payment method to re-select and no new code to
  // generate; this just re-displays the existing one and resumes the same
  // celebration/rating flow on confirmation).
  Future<void> _reopenPaymentCodeSheet(
    String paymentCode,
    String workerId,
    String workerName,
    double budget,
    String currencyCode,
  ) async {
    final workerConfirmed = await HostPaymentCodeSheet.show(
      context: context,
      gigId: widget.gigId,
      gigCollection: _collection,
      paymentCode: paymentCode,
      budget: budget,
      currencyCode: currencyCode,
      workerName: workerName,
      workerId: workerId,
    );
    if (!mounted || !workerConfirmed) return;

    await GigCompletionCelebration.show(
      context: context,
      title: 'Gig Complete!',
      subtitle: 'Payment confirmed — nice work getting this one done!',
      icon: Icons.emoji_events_rounded,
      accentColor: kAmber,
    );
    if (!mounted) return;

    if (workerId.isNotEmpty) {
      await RatingDialog.show(
        context: context,
        rateeId: workerId,
        rateeName: workerName,
        rateeRole: RateeRole.worker,
        gigId: widget.gigId,
        gigCollection: _collection,
        gigTitle: _data?['title'] as String? ?? 'Gig',
      );
    }
    if (mounted) Navigator.pop(context);
  }

  // Drop one worker from a multi-worker gig without touching the others —
  // the per-slot counterpart to _requestCancellation, and the same shape as
  // the worker's own request (WorkingUI._showCancelReasonDialog), so admin
  // review and the existing slot cleanup treat both identically.
  Future<void> _requestWorkerSlotCancellation(WorkerSlotModel worker) async {
    final controller = TextEditingController();
    try {
      final submitted =
          await showDialog<bool>(
            context: context,
            barrierDismissible: false,
            builder: (_) => _CancelReasonDialog(controller: controller),
          ) ??
          false;
      if (!submitted || !mounted) return;
      final reason = controller.text.trim();
      if (reason.isEmpty) return;

      await requestHostCancellationForWorker(
        gigCollection: _collection,
        gigId: widget.gigId,
        workerId: worker.workerId,
        workerStatus: worker.status,
        reason: reason,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Cancellation requested for ${worker.workerName}. Pending admin review.',
          ),
          backgroundColor: Colors.orange,
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to submit cancellation request: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    } finally {
      controller.dispose();
    }
  }

  // Multi-worker equivalent of _confirmCompleted — operates on a single
  // worker's own subcollection doc so paying/rating one worker never touches
  // any other worker's slot on the same gig.
  Future<void> _confirmWorkerSlotCompleted(WorkerSlotModel worker) async {
    final db = FirebaseFirestore.instance;
    final slotRef = db
        .collection(_collection)
        .doc(widget.gigId)
        .collection('workers')
        .doc(worker.workerId);

    // Multi-worker hourly gigs: the rate is on the PARENT gig doc (shared
    // across every slot), but the tracked work duration is this worker's
    // own — working_ui.dart writes workStartedAt/durationSeconds onto
    // their own workers/{workerId} doc, not the gig doc, so each worker
    // gets paid for their own actual time, not someone else's.
    final gigData = _data;
    final payType = gigData?['payType'] as String? ?? 'flat';
    final hourlyRate = (gigData?['hourlyRate'] as num?)?.toDouble();
    final payableAmount =
        (payType == 'hourly' &&
            hourlyRate != null &&
            worker.durationSeconds != null)
        ? hourlyPayAmount(hourlyRate, worker.durationSeconds!)
        : worker.rate;

    // Work invoice: the host reviews the worker's proof first. Approving
    // makes the invoice amount the default payment; a dispute stops here.
    final review = await _reviewWorkInvoice(worker.workerId);
    if (!review.proceed || !mounted) return;
    final payAmount = review.amount ?? payableAmount;

    final delivery = DeliveryPayment.fromData(gigData);
    if (GigDropoff.fromData(gigData) != null && delivery.receiverPays) {
      await _confirmReceiverPaysDelivery(
        ref: slotRef,
        workerId: worker.workerId,
        workerName: worker.workerName,
        amount: payAmount,
        currencyCode: worker.currencyCode,
        payment: delivery,
        slotWorkerId: worker.workerId,
        popWhenDone: false,
      );
      return;
    }

    String? paymentCode;
    final confirmation = await PaymentSelectionSheet.show(
      context: context,
      gigTitle: _data?['title'] as String? ?? 'Gig',
      budget: payAmount,
      currencyCode: worker.currencyCode,
      onConfirm: (paymentMethod, amount, adjustmentReason) async {
        paymentCode = _generatePaymentCode();
        await Future.wait([
          slotRef.update({
            'status': 'payment',
            'paymentMethod': paymentMethod,
            'paymentCode': paymentCode,
            'paymentInitiatedAt': FieldValue.serverTimestamp(),
            'finalAmount': amount,
            if (amount != payAmount) 'adjustedAmount': amount,
            if (adjustmentReason != null)
              'amountAdjustmentReason': adjustmentReason,
          }),
          db.collection('users').doc(worker.workerId).update({
            'slot': 'AVAILABLE',
          }),
        ]);
      },
    );
    if (!mounted || confirmation == null || paymentCode == null) return;

    final workerConfirmed = await HostPaymentCodeSheet.show(
      context: context,
      gigId: widget.gigId,
      gigCollection: _collection,
      paymentCode: paymentCode!,
      budget: confirmation.amount,
      currencyCode: worker.currencyCode,
      workerName: worker.workerName,
      workerId: worker.workerId,
      slotWorkerId: worker.workerId,
    );
    if (!mounted || !workerConfirmed) return;

    await GigCompletionCelebration.show(
      context: context,
      title: 'Worker Paid!',
      subtitle: '${worker.workerName} has been paid — nice work!',
      icon: Icons.emoji_events_rounded,
      accentColor: kAmber,
    );
    if (!mounted) return;

    await RatingDialog.show(
      context: context,
      rateeId: worker.workerId,
      rateeName: worker.workerName,
      rateeRole: RateeRole.worker,
      gigId: widget.gigId,
      gigCollection: _collection,
      gigTitle: _data?['title'] as String? ?? 'Gig',
      slotWorkerId: worker.workerId,
    );
  }

  Future<void> _selectWorker(Map<String, dynamic> applicant) async {
    final workerName = applicant['workerName'] as String? ?? 'Worker';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Theme.of(ctx).cardColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 28, 20, 0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  color: const Color(0xFF22C55E).withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.person_rounded,
                  color: Color(0xFF22C55E),
                  size: 24,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Select $workerName?',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(ctx).colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'This worker will be selected for the gig and notified to get started.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: kSub, height: 1.55),
              ),
              const SizedBox(height: 22),
              const Divider(height: 0.5, thickness: 0.5),
              IntrinsicHeight(
                child: Row(
                  children: [
                    Expanded(
                      child: TextButton(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: const RoundedRectangleBorder(
                            borderRadius: BorderRadius.only(
                              bottomLeft: Radius.circular(20),
                            ),
                          ),
                        ),
                        onPressed: () => Navigator.pop(ctx, false),
                        child: Text(
                          'Cancel',
                          style: TextStyle(color: kSub, fontSize: 15),
                        ),
                      ),
                    ),
                    const VerticalDivider(width: 0.5, thickness: 0.5),
                    Expanded(
                      child: TextButton(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: const RoundedRectangleBorder(
                            borderRadius: BorderRadius.only(
                              bottomRight: Radius.circular(20),
                            ),
                          ),
                        ),
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text(
                          'Select',
                          style: TextStyle(
                            color: Color(0xFF22C55E),
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (confirmed != true || !mounted) return;

    final data = _data;
    final workerSlots = (data?['workerSlots'] as num?)?.toInt() ?? 1;
    final workerId = applicant['workerId'] as String;

    // A worker can apply to several gigs but work only one at a time. If
    // another host got them first, don't select them here too. The server
    // (functions/src/applications.ts) withdraws their other applications
    // when they start a gig; this covers the moment before that lands, and
    // clears the stale application from this gig's list.
    bool busy = false;
    try {
      busy = await workerHasActiveGig(workerId);
    } catch (e) {
      debugPrint('[selectWorker] active-gig check failed: $e');
    }
    if (!mounted) return;
    if (busy) {
      unawaited(
        FirebaseFirestore.instance
            .collection(_collection)
            .doc(widget.gigId)
            .update({
              'applicants': FieldValue.arrayRemove([applicant]),
            })
            .catchError((Object e) {
              debugPrint('[selectWorker] stale applicant removal failed: $e');
            }),
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '$workerName was just assigned to another gig, so they can\'t be selected.',
          ),
          backgroundColor: Colors.orange,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    // Single-worker path. A transaction re-reads the gig so a double tap or
    // a second device can't assign it twice (previously a plain update, and
    // the second select silently replaced the first worker after they had
    // already been told they got the gig). Also removes the assigned worker
    // from `applicants` so they don't linger as if still pending.
    if (workerSlots <= 1) {
      final db = FirebaseFirestore.instance;
      final gigRef = db.collection(_collection).doc(widget.gigId);
      String? failureMsg;
      try {
        await db.runTransaction((tx) async {
          final gigSnap = await tx.get(gigRef);
          final gigData = gigSnap.data() ?? {};
          final assigned = gigData['workerId'] as String?;
          if (assigned != null && assigned.isNotEmpty) {
            failureMsg = assigned == workerId
                ? '$workerName is already selected for this gig.'
                : 'Another worker has already been selected for this gig.';
            return;
          }
          if (gigData['status'] != 'open') {
            failureMsg = 'This gig is no longer open for selection.';
            return;
          }
          final stillApplied = ((gigData['applicants'] as List?) ?? const [])
              .any((a) => a is Map && a['workerId'] == workerId);
          if (!stillApplied) {
            failureMsg = '$workerName is no longer applying for this gig.';
            return;
          }
          tx.update(gigRef, {
            'workerId': workerId,
            'assignedWorkerId': workerId,
            'assignedWorkerName': workerName,
            'status': 'navigating',
            'selectedAt': FieldValue.serverTimestamp(),
            'applicants': FieldValue.arrayRemove([applicant]),
          });
        });
      } catch (e) {
        failureMsg = 'Could not select this worker. Please try again.';
      }
      if (failureMsg != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(failureMsg!), backgroundColor: Colors.redAccent),
        );
      }
      return;
    }

    // Multi-worker path — repeatable: creates this worker's own subcollection
    // doc and transactionally claims one slot, leaving other applicants and
    // already-assigned workers untouched.
    final db = FirebaseFirestore.instance;
    final gigRef = db.collection(_collection).doc(widget.gigId);
    final hostId = FirebaseAuth.instance.currentUser?.uid ?? '';
    String? failureMsg;
    try {
      await db.runTransaction((tx) async {
        final gigSnap = await tx.get(gigRef);
        final gigData = gigSnap.data() ?? {};
        final slots = (gigData['workerSlots'] as num?)?.toInt() ?? 1;
        final filled = (gigData['filledSlotCount'] as num?)?.toInt() ?? 0;
        final rate =
            (gigData['ratePerSlot'] as num?)?.toDouble() ??
            (gigData['budget'] as num?)?.toDouble() ??
            0;
        final currencyCode = (gigData['currencyCode'] as String?) ?? 'USD';
        final hostName = (gigData['hostName'] as String?) ?? '';

        if (filled >= slots) {
          failureMsg = 'All worker slots are already filled.';
          return;
        }
        final slotRef = gigRef.collection('workers').doc(workerId);
        final slotSnap = await tx.get(slotRef);
        if (slotSnap.exists) {
          failureMsg = '$workerName is already selected for this gig.';
          return;
        }

        final newFilled = filled + 1;
        tx.set(
          slotRef,
          WorkerSlotModel(
            workerId: workerId,
            workerName: workerName,
            gigId: widget.gigId,
            gigCollection: _collection,
            hostId: hostId,
            hostName: hostName,
            rate: rate,
            currencyCode: currencyCode,
            status: 'navigating',
          ).toMap()..['selectedAt'] = FieldValue.serverTimestamp(),
        );
        tx.update(gigRef, {
          'filledSlotCount': newFilled,
          'status': newFilled >= slots ? 'filled' : 'partially_filled',
          'applicants': FieldValue.arrayRemove([applicant]),
          // Cleared now that a replacement is actually on the gig — from
          // here on, allFilledSlotsDone (comparing against the new
          // filledSlotCount) is what correctly reflects "done" again, not
          // this temporary override.
          'awaitingReplacement': FieldValue.delete(),
        });
      });
    } catch (e) {
      failureMsg = 'Could not select this worker. Please try again.';
    }
    if (failureMsg != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(failureMsg!), backgroundColor: Colors.redAccent),
      );
    }
  }

  // Stops a multi-worker Open Gig from accepting any more applicants — sets
  // slotsClosed without touching workerSlots/filledSlotCount (shrinking
  // workerSlots used to be how this worked, but that made a 1-filled gig
  // look single-worker — see slotsClosed's own doc comment above). Every
  // already-selected worker keeps running through their own independent
  // slot lifecycle untouched (_selectWorker/_confirmWorkerSlotCompleted);
  // this never cancels or force-completes anyone already on the gig.
  // Pending applicants are dropped silently — no notification, since
  // "you weren't picked" doesn't need to interrupt anyone.
  //
  // If every currently-filled slot is already done at this point (reached
  // via "Keep Looking" on the decision banner, then backing out before a
  // replacement was ever selected), this also finishes the job the same
  // way "Mark Complete" would — otherwise the gig would get stuck with
  // slotsClosed:true but status never reaching 'completed' (nothing else
  // would ever set it, since there's no remaining slot left to complete),
  // leaving no "Post Again" and no decision banner either.
  Future<void> _closeRemainingSlots() async {
    final data = _data;
    final workerSlots = (data?['workerSlots'] as num?)?.toInt() ?? 1;
    final filledSlotCount = (data?['filledSlotCount'] as num?)?.toInt() ?? 0;
    final slotsCompleted = (data?['slotsCompleted'] as num?)?.toInt() ?? 0;
    if (filledSlotCount <= 0) return;
    final remaining = workerSlots - filledSlotCount;
    final allFilledSlotsDone = slotsCompleted >= filledSlotCount;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Theme.of(ctx).cardColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 28, 20, 0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  color: kHostAccent.solid.withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.block_rounded,
                  color: kHostAccent.solid,
                  size: 24,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Close remaining spots?',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(ctx).colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                allFilledSlotsDone
                    ? 'Every worker on this gig is already done, so this '
                          "will also mark the gig as complete — it can't "
                          'be undone.'
                    : "You'll continue with the $filledSlotCount worker"
                          '${filledSlotCount == 1 ? '' : 's'} already on '
                          'this gig. The other $remaining open spot'
                          '${remaining == 1 ? '' : 's'} will stop accepting '
                          'applicants.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: kSub, height: 1.55),
              ),
              const SizedBox(height: 22),
              const Divider(height: 0.5, thickness: 0.5),
              IntrinsicHeight(
                child: Row(
                  children: [
                    Expanded(
                      child: TextButton(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: const RoundedRectangleBorder(
                            borderRadius: BorderRadius.only(
                              bottomLeft: Radius.circular(20),
                            ),
                          ),
                        ),
                        onPressed: () => Navigator.pop(ctx, false),
                        child: Text(
                          'Cancel',
                          style: TextStyle(color: kSub, fontSize: 15),
                        ),
                      ),
                    ),
                    const VerticalDivider(width: 0.5, thickness: 0.5),
                    Expanded(
                      child: TextButton(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: const RoundedRectangleBorder(
                            borderRadius: BorderRadius.only(
                              bottomRight: Radius.circular(20),
                            ),
                          ),
                        ),
                        onPressed: () => Navigator.pop(ctx, true),
                        child: Text(
                          'Close spots',
                          style: TextStyle(
                            color: kHostAccent.solid,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await FirebaseFirestore.instance
          .collection(_collection)
          .doc(widget.gigId)
          .update({
            'slotsClosed': true,
            'applicants': <Map<String, dynamic>>[],
            if (allFilledSlotsDone) 'status': 'completed',
          });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not close remaining spots. Please try again.'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  // The decision banner's "Mark Complete" — same permanent-closure shape as
  // _closeRemainingSlots (confirmation dialog, slotsClosed + cleared
  // applicants), plus the status write closing the gig actually needs since
  // the auto-complete transactions deliberately left it alone. No undo,
  // same as closing early.
  Future<void> _markGigComplete() async {
    final data = _data;
    final workerSlots = (data?['workerSlots'] as num?)?.toInt() ?? 1;
    final filledSlotCount = (data?['filledSlotCount'] as num?)?.toInt() ?? 0;
    final remaining = workerSlots - filledSlotCount;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Theme.of(ctx).cardColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 28, 20, 0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  color: kHostAccent.solid.withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.check_circle_outline_rounded,
                  color: kHostAccent.solid,
                  size: 24,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Mark gig as complete?',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(ctx).colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'The remaining $remaining open spot'
                '${remaining == 1 ? '' : 's'} will stop accepting '
                "applicants for good — this can't be undone. To bring "
                'someone on for this job later, use "Post Again" instead.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: kSub, height: 1.55),
              ),
              const SizedBox(height: 22),
              const Divider(height: 0.5, thickness: 0.5),
              IntrinsicHeight(
                child: Row(
                  children: [
                    Expanded(
                      child: TextButton(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: const RoundedRectangleBorder(
                            borderRadius: BorderRadius.only(
                              bottomLeft: Radius.circular(20),
                            ),
                          ),
                        ),
                        onPressed: () => Navigator.pop(ctx, false),
                        child: Text(
                          'Cancel',
                          style: TextStyle(color: kSub, fontSize: 15),
                        ),
                      ),
                    ),
                    const VerticalDivider(width: 0.5, thickness: 0.5),
                    Expanded(
                      child: TextButton(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: const RoundedRectangleBorder(
                            borderRadius: BorderRadius.only(
                              bottomRight: Radius.circular(20),
                            ),
                          ),
                        ),
                        onPressed: () => Navigator.pop(ctx, true),
                        child: Text(
                          'Mark Complete',
                          style: TextStyle(
                            color: kHostAccent.solid,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await FirebaseFirestore.instance
          .collection(_collection)
          .doc(widget.gigId)
          .update({
            'slotsClosed': true,
            'status': 'completed',
            'applicants': <Map<String, dynamic>>[],
          });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not mark this gig complete. Please try again.',
            ),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  // The decision banner's "Keep Looking" — the existing schedule may already
  // be well in the past by the time every filled worker finishes, so a new
  // one is required up front rather than silently reopening applications
  // under a stale date/time. awaitingReplacement is what actually flips
  // acceptingMoreSlots back on (see its own comment) — the new schedule
  // alone wouldn't, since allFilledSlotsDone stays true until a fresh
  // worker is selected.
  Future<void> _keepLookingWithNewSchedule() async {
    final now = DateTime.now();
    final pickedDate = await showDatePicker(
      context: context,
      initialDate: now,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
    );
    if (pickedDate == null || !mounted) return;

    final pickedTime = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.now(),
    );
    if (pickedTime == null || !mounted) return;

    final combined = DateTime(
      pickedDate.year,
      pickedDate.month,
      pickedDate.day,
      pickedTime.hour,
      pickedTime.minute,
    );

    try {
      await FirebaseFirestore.instance
          .collection(_collection)
          .doc(widget.gigId)
          .update({
            'scheduledDate': Timestamp.fromDate(combined),
            'awaitingReplacement': true,
          });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Schedule updated — now accepting applicants again.'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not update the schedule. Please try again.'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  // Removes one applicant from this gig's `applicants` array without
  // selecting/claiming a slot for them — used when a host blocks an
  // applicant from the profile sheet below.
  Future<void> _declineApplicant(Map<String, dynamic> applicant) async {
    try {
      await FirebaseFirestore.instance
          .collection(_collection)
          .doc(widget.gigId)
          .update({
            'applicants': FieldValue.arrayRemove([applicant]),
          });
    } catch (e) {
      debugPrint('[GigDetailSheet] decline applicant error: $e');
    }
  }

  Future<void> _showApplicantProfileSheet(
    Map<String, dynamic> applicant,
  ) async {
    final workerId = applicant['workerId'] as String? ?? '';
    final workerName = applicant['workerName'] as String? ?? 'Worker';
    if (workerId.isEmpty) return;
    final requiredSkills = ((_data?['requiredSkills'] as List<dynamic>? ?? []))
        .map((s) => s.toString())
        .toList();

    await UserProfileScreen.push(
      context,
      uid: workerId,
      fallbackName: workerName,
      surface: 'profile',
      role: RateeRole.worker,
      matchSkillsForCompletedGigs: requiredSkills,
      onBlocked: () => _declineApplicant(applicant),
    );
  }

  Widget _buildApplicantsSection(
    List<Map<String, dynamic>> applicants, {
    required int workerSlots,
    required int filledSlotCount,
    required bool isMultiWorker,
    required VoidCallback onCloseRemainingSlots,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = activeGigTextPrimary(isDark);

    return TutorialAnchor(
      id: 'openGig.applicants',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'INTERESTED WORKERS',
                style: TextStyle(
                  color: onSurface,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.3,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: kHostAccent.solid.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  isMultiWorker
                      ? '$filledSlotCount of $workerSlots'
                      : '${applicants.length}',
                  style: TextStyle(
                    color: kHostAccent.onWhiteText,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          if (isMultiWorker) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Text(
                  'Spots filled',
                  style: TextStyle(
                    color: activeGigTextMuted(isDark),
                    fontSize: 11,
                  ),
                ),
                const Spacer(),
                Text(
                  '$filledSlotCount/$workerSlots',
                  style: TextStyle(
                    color: onSurface,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: workerSlots > 0 ? filledSlotCount / workerSlots : 0,
                minHeight: 8,
                backgroundColor: _hostSheetNeutralSurface(isDark),
                color: kHostAccent.solid,
              ),
            ),
            if (filledSlotCount > 0) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: onCloseRemainingSlots,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 4,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    'Close remaining spots',
                    style: TextStyle(
                      color: activeGigTextMuted(isDark),
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      decoration: TextDecoration.underline,
                      decorationColor: activeGigTextMuted(isDark),
                    ),
                  ),
                ),
              ),
            ],
          ],
          const SizedBox(height: 10),
          if (applicants.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 20),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _hostSheetRowSurface(isDark),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: activeGigCardBorder(isDark)),
              ),
              child: Text(
                'No interested workers yet',
                style: TextStyle(
                  color: activeGigTextMuted(isDark),
                  fontSize: 13,
                ),
              ),
            )
          else
            Column(
              children: applicants.asMap().entries.map((entry) {
                final i = entry.key;
                final applicant = entry.value;
                final workerId = applicant['workerId'] as String? ?? '';
                final name = applicant['workerName'] as String? ?? 'Worker';
                final isLast = i == applicants.length - 1;
                return Padding(
                  padding: EdgeInsets.only(bottom: isLast ? 0 : 8),
                  child: _ApplicantTile(
                    key: ValueKey('applicant_$workerId'),
                    workerId: workerId,
                    workerName: name,
                    accentColor: kHostAccent.solid,
                    onSelect: () => _selectWorker(applicant),
                    onViewProfile: () => _showApplicantProfileSheet(applicant),
                  ),
                );
              }).toList(),
            ),
        ],
      ),
    );
  }

  // Every gig type flows through this same ActiveGigProgressCard once
  // active — each just anchors it under its own flow's step id.
  Widget _maybeTutorialAnchor(Widget child) {
    final anchorId = switch (widget.gigType) {
      'quick' => 'quickGig.detail.progress',
      'open' => 'openGig.detail.progress',
      'offered' => 'offeredGig.detail.progress',
      _ => null,
    };
    if (anchorId == null) return child;
    return TutorialAnchor(id: anchorId, child: child);
  }

  // Wraps the status dot + label shown while an Offered Gig is still
  // waiting for the assigned worker to respond. Quick Gig has its own
  // dedicated searching sheet, and Open Gig's equivalent moment is the
  // applicants list (see _buildApplicantsSection), so only Offered needs
  // this one.
  Widget _maybeStatusAnchor(Widget child) {
    if (widget.gigType != 'offered') return child;
    return TutorialAnchor(id: 'offeredGig.status', child: child);
  }

  // The live map + its overlay chips. This screen is a full page (pushed
  // via Navigator, not a showModalBottomSheet/DraggableScrollableSheet) —
  // see the worker's WorkingUI, which embeds the same kind of live map the
  // same way. A resizable bottom sheet doesn't keep a native map view's
  // clip bounds in sync while its ancestor is being actively resized (the
  // sheet's slide-up entrance, or dragging its extent), which is what
  // caused a stale/oversized native surface to paint over content below
  // it — a plain full-screen route never resizes, so that class of bug
  // doesn't apply here.
  Widget _buildMapArea({
    required Widget liveMap,
    required String? primaryLabel,
    required String? secondaryLabel,
    required bool showLiveBadge,
    required VoidCallback onOpen,
    // Hidden for the single-worker active screen's full-bleed map, where a
    // draggable bottom sheet already lets the host reveal the full map by
    // dragging — a redundant fullscreen button there would just be clutter.
    bool showExpandButton = true,
    // Clears whatever floats above this map (e.g. a back button row) at
    // the caller's site — defaults to the corner inset used everywhere
    // else this is called from.
    double topOffset = 8,
  }) {
    return Stack(
      fit: StackFit.expand,
      children: [
        liveMap,
        if (primaryLabel != null)
          Positioned(
            left: 8,
            top: topOffset,
            child: MapInfoChip(
              primaryLabel: primaryLabel,
              primaryDotColor: kActiveGigSuccessGreen,
              secondaryLabel: secondaryLabel ?? '',
              secondaryDotColor: kHostAccent.solid,
            ),
          ),
        if (showLiveBadge)
          Positioned(right: 8, top: topOffset, child: const LiveBadge()),
        if (showExpandButton)
          Positioned(
            left: 10,
            bottom: 10,
            child: MapRoundButton(
              icon: Icons.fullscreen_rounded,
              onTap: onOpen,
            ),
          ),
      ],
    );
  }

  // Formats an hours estimate compactly, e.g. 4 -> "4 hrs", 1.5 -> "1.5 hrs".
  String _fmtDurationHours(double hours) {
    final trimmed = hours == hours.roundToDouble()
        ? hours.toStringAsFixed(0)
        : hours.toStringAsFixed(1);
    return '$trimmed hr${hours == 1 ? '' : 's'}';
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardColor = Theme.of(context).cardColor;
    final data = _data;

    if (data == null) {
      return Scaffold(
        backgroundColor: cardColor,
        appBar: AppBar(
          backgroundColor: cardColor,
          elevation: 0,
          foregroundColor: activeGigTextPrimary(isDark),
        ),
        body: const SkeletonDetail(),
      );
    }

    final status = data['status'] as String? ?? '';
    final title = data['title'] as String? ?? 'Gig';
    final budget = (data['budget'] as num?)?.toDouble() ?? 0;
    final currencyCode = (data['currencyCode'] as String?) ?? 'USD';
    final address = data['address'] as String? ?? '';
    final scheduledDate = data['scheduledDate'] as Timestamp?;
    final geo = data['location'] as GeoPoint?;
    final gigLocation = geo != null
        ? LatLng(geo.latitude, geo.longitude)
        : null;
    final workerGeo = data['workerLocation'] as GeoPoint?;
    final workerLocation = workerGeo != null
        ? LatLng(workerGeo.latitude, workerGeo.longitude)
        : null;
    final workerName =
        data['assignedWorkerName'] as String? ??
        data['workerName'] as String? ??
        '';
    final workerId =
        data['assignedWorkerId'] as String? ??
        data['workerId'] as String? ??
        '';
    final workerSlots = (data['workerSlots'] as num?)?.toInt() ?? 1;
    final filledSlotCount = (data['filledSlotCount'] as num?)?.toInt() ?? 0;
    // Incremented atomically by host_payment_code_sheet.dart /
    // worker_payment_confirm_sheet.dart each time a worker's slot finishes
    // — comparing it against filledSlotCount (not workerSlots) is how we
    // know every *currently-filled* slot is done, regardless of whether
    // every originally-requested slot ever got filled.
    final slotsCompleted = (data['slotsCompleted'] as num?)?.toInt() ?? 0;
    final isMultiWorker = workerSlots > 1;
    // Set by _closeRemainingSlots — stops taking new applicants without
    // touching workerSlots/status, since shrinking workerSlots down to
    // filledSlotCount would make a 1-filled multi-worker gig look
    // single-worker (isMultiWorker false) and drop it out of the
    // multi-worker active branch below, hiding the selected worker's
    // tracking entirely.
    final slotsClosed = data['slotsClosed'] == true;
    // scanning = no worker dispatched yet; in_progress = dispatched, awaiting response
    final isSearching = status == 'scanning' || status == 'in_progress';
    // A multi-worker Offered Gig starts with every named worker already
    // sitting at status:'offered' and filledSlotCount still 0 — awaiting
    // their individual accept/decline, not "unfilled" the way an Open
    // Gig with no applicants yet would be.
    final isAwaitingOfferResponses =
        widget.gigType == 'offered' && status == 'offered';
    final isActive = isMultiWorker
        // A multi-worker Quick Gig actively searching for its first
        // slot (filledSlotCount still 0) is still "active" — otherwise
        // it'd fall through to the static non-active layout instead of
        // showing the searching state.
        ? (filledSlotCount > 0 || isSearching || isAwaitingOfferResponses)
        : _activeStatuses.contains(status);
    // True once every currently-filled slot has finished, even if some
    // slots were never filled — see host_payment_code_sheet.dart /
    // worker_payment_confirm_sheet.dart, which leave `status` alone in
    // exactly this situation (rather than auto-completing) so the decision
    // banner below can ask the host what to do with the empty slot.
    final allFilledSlotsDone =
        filledSlotCount > 0 && slotsCompleted >= filledSlotCount;
    // Set by "Keep Looking" in the decision banner below — lets the host
    // resume accepting applicants (under a freshly-picked schedule)
    // without that immediately looking "done" again the moment a new
    // worker is selected clears it back out.
    final awaitingReplacement = data['awaitingReplacement'] == true;
    final acceptingMoreSlots =
        widget.gigType == 'open' &&
        !slotsClosed &&
        status != 'cancelled' &&
        status != 'cancellation_requested' &&
        // A multi-worker gig auto-completes once every currently-filled
        // slot finishes AND there's no open slot left to ask about (see
        // allFilledSlotsDone's comment). Picking up work on a finished gig
        // should go through "Post Again" instead — there's no undo here.
        status != 'completed' &&
        (!allFilledSlotsDone || awaitingReplacement) &&
        (isMultiWorker ? filledSlotCount < workerSlots : status == 'open');
    final isTaskComplete = status == 'task_complete';
    final isPaymentPending = status == 'payment';
    final paymentCode = data['paymentCode'] as String? ?? '';
    final progressStatus = status == 'cancellation_requested'
        ? (data['lastProgressStatus'] as String? ?? 'working')
        : status;
    final isWorking = progressStatus == 'working';
    // Written by working_ui.dart's _startWork() the moment the worker taps
    // in — lets the host see a live-ticking "time on the job" counter.
    final workStartedAt = (data['workStartedAt'] as Timestamp?)?.toDate();
    // Written by working_ui.dart's _completeWork() when the worker taps
    // done — the stopwatch-tracked total, not an estimate.
    final durationSeconds = (data['durationSeconds'] as num?)?.toInt();
    final payType = data['payType'] as String? ?? 'flat';
    final hourlyRate = (data['hourlyRate'] as num?)?.toDouble();
    final workDurationHours = (data['workDurationHours'] as num?)?.toDouble();
    final payableAmount =
        (payType == 'hourly' && hourlyRate != null && durationSeconds != null)
        ? hourlyPayAmount(hourlyRate, durationSeconds)
        : budget;
    // `finalAmount` is written unconditionally once the host confirms the
    // payment method (see _confirmCompleted) — reopening the code sheet
    // must show that same confirmed figure, not silently recompute/revert.
    final finalPayableAmount =
        (data['finalAmount'] as num?)?.toDouble() ??
        (data['adjustedAmount'] as num?)?.toDouble() ??
        payableAmount;
    final resolvedWorkerName = isSearching
        ? 'Searching for worker…'
        : (workerName.isNotEmpty ? workerName : 'Worker');
    final hostStep = gigStepFromStatus(progressStatus);
    final isDeliveryGig = GigDropoff.fromData(data) != null;
    final hostStepIndex = GigStep.values.indexOf(hostStep);
    final hostCopy = isSearching
        ? const GigStepCopy(
            'Finding the best nearby worker',
            "Hold tight — you’ll be notified the moment someone accepts.",
          )
        : _receiverPaysCopy(
                hostStep,
                isDeliveryGig ? DeliveryPayment.fromData(data) : null,
                resolvedWorkerName,
                CurrencyFormatter.format(payableAmount, currencyCode),
              ) ??
              hostInstructionFor(
                hostStep,
                workerName: resolvedWorkerName,
                amount: budget,
                currencyCode: currencyCode,
                delivery: isDeliveryGig,
              );
    final showCancelGig = ![
      'completed',
      'cancelled',
      'no_worker',
      'task_complete',
      'payment',
      'cancellation_requested',
    ].contains(status);
    final createdAt = data['createdAt'] as Timestamp?;
    final applicantsList = List<Map<String, dynamic>>.from(
      (data['applicants'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>(),
    );
    final hostMapDistanceText = (gigLocation != null && workerLocation != null)
        ? ' · ${fmtDist(const ll.Distance().as(ll.LengthUnit.Meter, ll.LatLng(gigLocation.latitude, gigLocation.longitude), ll.LatLng(workerLocation.latitude, workerLocation.longitude)))} away'
        : '';

    // ── Single-worker active gig: map full-bleed at top, scrollable
    // content in a fixed (never-resized) sheet below — same structure as
    // the worker's WorkingUI. Multi-worker active gigs keep the older
    // inline-map-card layout for now, since their map lives inside
    // _MultiWorkerSection (shared across every worker's pin) rather than
    // being a single tracked person the way this branch is.
    if (isActive && !isMultiWorker) {
      final topInset = MediaQuery.of(context).padding.top;
      final statusLabel = isSearching
          ? 'Searching for worker…'
          : _hostStatusChipLabel(
              hostStep,
              resolvedWorkerName,
              delivery: isDeliveryGig,
            );

      final contentColumn = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Progress card: stepper + host-perspective instructions ──
          // Hidden while searching — shown only after a worker accepts.
          if (!isSearching) ...[
            _maybeTutorialAnchor(
              ActiveGigProgressCard(
                stepIndex: hostStepIndex,
                title: hostCopy.title,
                body: hostCopy.body,
                arrivedPromptVisible: false,
                onConfirmArrival: () {},
                isCancelPending: false,
                showStartGig: false,
                onStartGig: () {},
                showGigComplete: isTaskComplete,
                onGigComplete: _confirmCompleted,
                accent: kHostAccent,
                stepLabels: isDeliveryGig
                    ? kStepLabelsHostDelivery
                    : kStepLabelsHost,
              ),
            ),
            if (isDeliveryGig)
              DeliveryPhotosCard(
                collection: _collection,
                gigId: widget.gigId,
                margin: const EdgeInsets.only(top: 12),
              ),
            if (isWorking && workStartedAt != null) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: kHostAccent.solid.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: kHostAccent.solid.withValues(alpha: 0.4),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.timer_rounded,
                      color: kHostAccent.solid,
                      size: 14,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Worker is on the job',
                        style: TextStyle(
                          color: kHostAccent.solid,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    LiveWorkDuration(
                      startedAt: workStartedAt,
                      color: kHostAccent.solid,
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
          ],

          // ── Total work duration (hourly amount owed) ──────────
          if (isTaskComplete && durationSeconds != null) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: kHostAccent.solid.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: kHostAccent.solid.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.timer_outlined,
                    color: kHostAccent.solid,
                    size: 14,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      payType == 'hourly'
                          ? 'Total work duration · ${CurrencyFormatter.format(payableAmount, currencyCode)}'
                          : 'Total work duration',
                      style: TextStyle(
                        color: kHostAccent.solid,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    fmtWorkDuration(durationSeconds),
                    style: TextStyle(
                      color: kHostAccent.solid,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
          ],

          // ── Reopen payment code (host backed out of it earlier) ──
          if (isPaymentPending && paymentCode.isNotEmpty) ...[
            SizedBox(
              width: double.infinity,
              height: 46,
              child: ElevatedButton.icon(
                onPressed: () => _reopenPaymentCodeSheet(
                  paymentCode,
                  workerId,
                  workerName,
                  finalPayableAmount,
                  currencyCode,
                ),
                icon: const Icon(Icons.qr_code_rounded, size: 20),
                label: const Text(
                  'Show Payment Code',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: kActiveGigSuccessGreen,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
          ],

          // ── Gig + worker card ────────────────────────────────
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: activeGigCardBg(isDark),
              borderRadius: BorderRadius.circular(kActiveGigCardRadius),
              border: Border.all(color: activeGigCardBorder(isDark)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: TextStyle(
                          color: activeGigTextPrimary(isDark),
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                        ),
                      ),
                    ),
                    RichText(
                      textAlign: TextAlign.right,
                      text: TextSpan(
                        children: [
                          TextSpan(
                            text: CurrencyFormatter.format(
                              payType == 'hourly' && hourlyRate != null
                                  ? hourlyRate
                                  : budget,
                              currencyCode,
                            ),
                            style: TextStyle(
                              color: kHostAccent.onWhiteText,
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          // Flat rate: just the total.
                          if (payType == 'hourly')
                          TextSpan(
                            text: ' / hr',
                            style: TextStyle(
                              color: activeGigTextMuted(isDark),
                              fontSize: 10,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (address.isNotEmpty || scheduledDate != null) ...[
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.location_on_outlined,
                        color: activeGigTextMuted(isDark),
                        size: 14,
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          [
                            dedupedAddress(address),
                            scheduledDate != null
                                ? _fmtScheduledShort(scheduledDate)
                                : 'Flexible',
                          ].join(' · '),
                          style: TextStyle(
                            color: activeGigTextMuted(isDark),
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                HostLocationRequestsCard(
                  collection: _collection,
                  gigId: widget.gigId,
                  isDark: isDark,
                  padding: const EdgeInsets.only(top: 12),
                ),
                if (_description.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  GigDescriptionBlock(text: _description, accent: kHostAccent.onWhiteText),
                ],
                if (_petInfo != null) ...[
                  const SizedBox(height: 12),
                  _petBlock(isDark),
                ],
                // Worker profile only shown after acceptance — not during dispatch.
                if (workerId.isNotEmpty && !isSearching) ...[
                  const SizedBox(height: 14),
                  Divider(
                    height: 0,
                    thickness: 1,
                    color: activeGigDividerColor(isDark),
                  ),
                  const SizedBox(height: 14),
                  _WorkerProfileCard(
                    key: ValueKey('worker_$workerId'),
                    gigId: widget.gigId,
                    workerId: workerId,
                    workerName: resolvedWorkerName,
                    gig: _data,
                  ),
                ],
              ],
            ),
          ),

          // ── Cancel gig ────────────────────────────────────────
          if (showCancelGig) ...[
            const SizedBox(height: 20),
            CancelGigSection(
              onPressed: _requestCancellation,
              caption:
                  'Cancelling now notifies $resolvedWorkerName · frequent cancellations affect your host rating',
            ),
          ],
        ],
      );

      Widget scrollableFor(ScrollController? controller) =>
          SingleChildScrollView(
            controller: controller,
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: contentColumn,
          );

      if (gigLocation == null) {
        // No location on record — fall back to the plain header instead
        // of a map section with nothing to show.
        return Scaffold(
          backgroundColor: activeGigScreenBg(isDark),
          body: Column(
            children: [
              ActiveGigHeader(
                title: isSearching ? 'Finding a Worker' : 'Gig in Progress',
                statusLabel: statusLabel,
                onBack: () => Navigator.pop(context),
                accent: kHostAccent,
              ),
              Expanded(child: scrollableFor(null)),
            ],
          ),
        );
      }

      return Scaffold(
        backgroundColor: activeGigScreenBg(isDark),
        body: Stack(
          children: [
            // ── Full-screen map, always underneath ────────────────────
            Positioned.fill(
              child: _buildMapArea(
                liveMap: _GigTrackingMap(
                  gigLocation: gigLocation,
                  dropoffLocation: _dropoffLatLng(data),
                  toDropoff: _onDeliveryLeg(data),
                  workerLocation: workerLocation,
                  workerId: workerId.isNotEmpty ? workerId : null,
                  workerName: resolvedWorkerName,
                  // Keeps the fitted route/markers centered in the strip
                  // still visible above the sheet, instead of behind it.
                  bottomPadding:
                      MediaQuery.of(context).size.height *
                      (_sheetCollapsed ? _sheetMin : _sheetInitial),
                ),
                primaryLabel: resolvedWorkerName,
                secondaryLabel: 'Your gig$hostMapDistanceText',
                showLiveBadge: workerLocation != null,
                // Dragging the sheet down already reveals the full map, so
                // the fullscreen button is redundant here.
                showExpandButton: false,
                topOffset: topInset + 56,
                onOpen: () {},
              ),
            ),

            // ── Floating back button over the map ─────────────────────
            Positioned(
              top: topInset + 10,
              left: 12,
              child: MapRoundButton(
                icon: Icons.arrow_back_ios_new_rounded,
                onTap: () => Navigator.pop(context),
              ),
            ),

            // ── Draggable bottom sheet — drag down to reveal the full
            // map, snaps between _sheetMin (collapsed) and _sheetInitial.
            DraggableScrollableSheet(
              controller: _sheetController,
              initialChildSize: _sheetInitial,
              minChildSize: _sheetMin,
              maxChildSize: _sheetInitial,
              snap: true,
              snapSizes: const [_sheetMin, _sheetInitial],
              builder: (ctx, scrollController) => Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: activeGigScreenBg(isDark),
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(24),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: isDark ? 0.4 : 0.08,
                      ),
                      blurRadius: 16,
                      offset: const Offset(0, -4),
                    ),
                  ],
                ),
                child: SafeArea(
                  top: false,
                  child: Column(
                    children: [
                      // Drag handled manually (jumpTo/animateTo) rather
                      // than relying solely on the sheet's built-in
                      // scroll-position-driven drag, since that
                      // coordination can get out-competed by the native
                      // map view sitting underneath wherever the sheet
                      // overlaps it.
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onVerticalDragUpdate: (details) {
                          if (!_sheetController.isAttached) return;
                          final screenHeight = MediaQuery.of(
                            context,
                          ).size.height;
                          final newSize =
                              (_sheetController.size -
                                      details.delta.dy / screenHeight)
                                  .clamp(_sheetMin, _sheetInitial);
                          _sheetController.jumpTo(newSize);
                        },
                        onVerticalDragEnd: (details) {
                          if (!_sheetController.isAttached) return;
                          final current = _sheetController.size;
                          final mid = (_sheetMin + _sheetInitial) / 2;
                          final target = current < mid
                              ? _sheetMin
                              : _sheetInitial;
                          _sheetController.animateTo(
                            target,
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOut,
                          );
                        },
                        child: Container(
                          width: double.infinity,
                          color: Colors.transparent,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Center(
                            child: Container(
                              width: 40,
                              height: 4,
                              decoration: BoxDecoration(
                                color: isDark ? Colors.white24 : Colors.black12,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Expanded(child: scrollableFor(scrollController)),
                    ],
                  ),
                ),
              ),
            ),

            // ── Arrow-up button — only while the sheet is collapsed ───
            if (_sheetCollapsed)
              Positioned(
                right: 16,
                bottom: 24 + MediaQuery.of(context).padding.bottom,
                child: MapRoundButton(
                  icon: Icons.keyboard_arrow_up_rounded,
                  onTap: _toggleSheet,
                ),
              ),
          ],
        ),
      );
    }

    // ── Multi-worker active gig: same map-at-top shell as the
    // single-worker branch above. The shared map here shows a live,
    // non-interactive overview of every worker's pin (tap-to-select and
    // route-drawing still live in the fullscreen tracking view, reached
    // via _MultiWorkerSection's own expand button inside the sheet).
    if (isActive && isMultiWorker) {
      final topInset = MediaQuery.of(context).padding.top;
      final statusLabel = isSearching
          ? 'Finding Workers'
          : isAwaitingOfferResponses
          ? 'Awaiting Responses'
          : 'Gig in Progress';

      final contentColumn = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (GigDropoff.fromData(data) != null)
            DeliveryPhotosCard(collection: _collection, gigId: widget.gigId),
          // ── Gig info — same "title + status dot" / info-grid layout
          // as the static (else) branch below, so multi-worker gigs
          // read the same as Open/Offered while active. _MultiWorkerSection
          // only covers each worker's own slot, not these shared gig
          // details, so this would otherwise never be shown.
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: activeGigTextPrimary(isDark),
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _maybeStatusAnchor(
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: _gigTypeAccent(widget.gigType),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      _hostSheetStatusLabel(status),
                      style: TextStyle(
                        color: _gigTypeAccent(widget.gigType),
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            [
              _gigTypeLabel(widget.gigType),
              if (createdAt != null) 'posted ${_timeAgo(createdAt.toDate())}',
            ].join(' · '),
            style: TextStyle(color: activeGigTextMuted(isDark), fontSize: 11),
          ),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _InfoGridCell(
                  icon: Icons.payments_rounded,
                  label: 'PAY',
                  isDark: isDark,
                  child: RichText(
                    text: TextSpan(
                      children: [
                        TextSpan(
                          text: CurrencyFormatter.format(
                            payType == 'hourly' && hourlyRate != null
                                ? hourlyRate
                                : budget,
                            currencyCode,
                          ),
                          style: TextStyle(
                            color: kHostAccent.onWhiteText,
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        // Flat rate: per-worker hint (this branch is multi-worker).
                        TextSpan(
                          text: payType == 'hourly' ? ' / hr' : ' / worker',
                          style: TextStyle(
                            color: activeGigTextMuted(isDark),
                            fontSize: 10,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _InfoGridCell(
                  icon: Icons.event_rounded,
                  label: 'SCHEDULE',
                  isDark: isDark,
                  value: scheduledDate != null
                      ? _fmtScheduleGrid(scheduledDate)
                      : 'Flexible',
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _InfoGridCell(
            icon: Icons.groups_rounded,
            label: 'WORKERS NEEDED',
            isDark: isDark,
            value: '$filledSlotCount of $workerSlots filled',
          ),
          if (workDurationHours != null) ...[
            const SizedBox(height: 14),
            _InfoGridCell(
              icon: Icons.hourglass_bottom_rounded,
              label: 'WORK DURATION',
              isDark: isDark,
              value: '~${_fmtDurationHours(workDurationHours)} (estimate)',
            ),
          ],
          if (address.isNotEmpty) ...[
            const SizedBox(height: 14),
            _InfoGridCell(
              icon: Icons.location_on_outlined,
              label: GigDropoff.fromData(_data) != null ? 'PICK-UP' : 'LOCATION',
              isDark: isDark,
              value: dedupedAddress(address),
            ),
          ],
          // Delivery / errand gig: where it goes.
          if (GigDropoff.fromData(_data) case final drop?) ...[
            const SizedBox(height: 14),
            _InfoGridCell(
              icon: Icons.flag_rounded,
              label: drop.distanceKm != null
                  ? 'DROP-OFF · ${drop.distanceKm!.toStringAsFixed(1)} KM'
                  : 'DROP-OFF',
              isDark: isDark,
              value: addressOrPlace(drop.address, drop.place).isNotEmpty ? dedupedAddress(addressOrPlace(drop.address, drop.place)) : '—',
            ),
          ],
          HostLocationRequestsCard(
            collection: _collection,
            gigId: widget.gigId,
            isDark: isDark,
            padding: const EdgeInsets.only(top: 14),
          ),
          if (_description.isNotEmpty) ...[
            const SizedBox(height: 14),
            GigDescriptionBlock(text: _description, accent: kHostAccent.onWhiteText),
          ],
          if (_petInfo != null) ...[
            const SizedBox(height: 14),
            _petBlock(isDark),
          ],
          // Photos the host attached when posting
          if (((_data?['images'] as List?) ?? const []).isNotEmpty) ...[
            const SizedBox(height: 14),
            GigImagesStrip(
              urls: ((_data?['images'] as List?) ?? const []).whereType<String>().toList(),
              height: 96,
            ),
          ],
          const SizedBox(height: 16),

          if (acceptingMoreSlots) ...[
            _buildApplicantsSection(
              applicantsList,
              workerSlots: workerSlots,
              filledSlotCount: filledSlotCount,
              isMultiWorker: isMultiWorker,
              onCloseRemainingSlots: _closeRemainingSlots,
            ),
            const SizedBox(height: 16),
          ] else if (isMultiWorker &&
              filledSlotCount < workerSlots &&
              !slotsClosed &&
              status != 'completed' &&
              allFilledSlotsDone &&
              !awaitingReplacement) ...[
            // Every currently-filled slot just finished, but the host never
            // filled every slot and never closed the rest either — rather
            // than silently guessing (auto-complete, or keep recruiting
            // under a schedule that may already be stale), ask directly.
            // Whichever the host picks here is final: "Mark Complete" is
            // the same permanent close as _closeRemainingSlots (no undo),
            // and "Keep Looking" requires a fresh schedule before it
            // reopens applications, since the original one may have
            // already passed.
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: _hostSheetNeutralSurface(isDark),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'This gig didn\'t fill all its slots',
                    style: TextStyle(
                      color: activeGigTextPrimary(isDark),
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Mark it complete, or keep looking for another worker '
                    'for the remaining ${workerSlots - filledSlotCount} spot'
                    '${workerSlots - filledSlotCount == 1 ? '' : 's'}?',
                    style: TextStyle(
                      color: activeGigTextMuted(isDark),
                      fontSize: 11.5,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _keepLookingWithNewSchedule,
                          style: OutlinedButton.styleFrom(
                            side: BorderSide(
                              color: activeGigCardBorder(isDark),
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: Text(
                            'Keep Looking',
                            style: TextStyle(
                              color: activeGigTextPrimary(isDark),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: ElevatedButton(
                          onPressed: _markGigComplete,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: kHostAccent.solid,
                            foregroundColor: Colors.white,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const Text(
                            'Mark Complete',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
          ],
          _MultiWorkerSection(
            gigId: widget.gigId,
            gigCollection: _collection,
            gigTitle: title,
            gigLocation: gigLocation,
            workerSlots: workerSlots,
            filledSlotCount: filledSlotCount,
            onMarkPaid: _confirmWorkerSlotCompleted,
            onRequestCancellation: _requestWorkerSlotCancellation,
            buildMapArea: _buildMapArea,
            isDelivery: GigDropoff.fromData(data) != null,
            dropoffLocation: _dropoffLatLng(data),
            showEmbeddedMap: gigLocation == null,
            selectedWorkerId: _selectedMultiWorkerId,
            onSelectWorker: _toggleMultiWorkerSelection,
          ),
          if (showCancelGig) ...[
            const SizedBox(height: 20),
            CancelGigSection(
              onPressed: _requestCancellation,
              caption:
                  'Cancelling now notifies assigned workers · frequent cancellations affect your host rating',
            ),
          ],
          // ── Post Again — a multi-worker gig still renders via this
          // active branch even once done (isActive only checks
          // filledSlotCount > 0, not status), so the plain non-active
          // branch's status-based Post Again button below is never
          // reached here. `status` itself reliably reaches 'completed'
          // on its own now — see host_payment_code_sheet.dart /
          // worker_payment_confirm_sheet.dart, which mark the gig
          // completed the moment every currently-filled slot finishes
          // (whether or not every slot was ever filled), in the same
          // write that finishes the last slot — so checking it directly
          // here is enough, no need to re-derive it from the workers
          // stream.
          if (status == 'completed')
            Padding(
              padding: const EdgeInsets.only(top: 20),
              child: SizedBox(
                width: double.infinity,
                height: 48,
                child: OutlinedButton.icon(
                  onPressed: _postAgain,
                  icon: const Icon(Icons.replay_rounded, size: 18),
                  label: const Text(
                    'Post Again',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: activeGigTextPrimary(isDark),
                    side: BorderSide(color: activeGigCardBorder(isDark)),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ),
            ),
        ],
      );

      Widget scrollableFor(ScrollController? controller) =>
          SingleChildScrollView(
            controller: controller,
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: contentColumn,
          );

      if (gigLocation == null) {
        // No location on record — fall back to the plain header instead
        // of a map section with nothing to show (_MultiWorkerSection
        // keeps its own embedded map hidden in this case too, above).
        return Scaffold(
          backgroundColor: activeGigScreenBg(isDark),
          body: Column(
            children: [
              ActiveGigHeader(
                title: statusLabel,
                statusLabel: '$filledSlotCount of $workerSlots filled',
                onBack: () => Navigator.pop(context),
                accent: kHostAccent,
              ),
              Expanded(child: scrollableFor(null)),
            ],
          ),
        );
      }

      return Scaffold(
        backgroundColor: activeGigScreenBg(isDark),
        body: Stack(
          children: [
            // ── Full-screen map, always underneath ────────────────────
            Positioned.fill(
              child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                stream: workersRef(_collection, widget.gigId).snapshots(),
                builder: (context, snap) {
                  final liveWorkers = (snap.data?.docs ?? const [])
                      .map((d) => WorkerSlotModel.fromDoc(d))
                      .where(
                        (w) =>
                            w.workerLocation != null &&
                            _workerIsTrackable(w.status),
                      )
                      .toList();
                  final effectiveSelectedId =
                      liveWorkers.any(
                        (w) => w.workerId == _selectedMultiWorkerId,
                      )
                      ? _selectedMultiWorkerId
                      : null;
                  return _MultiWorkerTrackingMap(
                    gigLocation: gigLocation,
                    dropoffLocation: _dropoffLatLng(data),
                    workers: liveWorkers,
                    selectedWorkerId: effectiveSelectedId,
                    onWorkerTap: _toggleMultiWorkerSelection,
                    // Keeps the fitted worker pins centered in the strip
                    // still visible above the sheet, instead of behind it.
                    bottomPadding:
                        MediaQuery.of(context).size.height *
                        (_sheetCollapsed ? _sheetMin : _sheetInitial),
                  );
                },
              ),
            ),

            // ── Floating back button over the map ─────────────────────
            Positioned(
              top: topInset + 10,
              left: 12,
              child: MapRoundButton(
                icon: Icons.arrow_back_ios_new_rounded,
                onTap: () => Navigator.pop(context),
              ),
            ),

            // ── Draggable bottom sheet — drag down to reveal the full
            // map, snaps between _sheetMin (collapsed) and _sheetInitial.
            DraggableScrollableSheet(
              controller: _sheetController,
              initialChildSize: _sheetInitial,
              minChildSize: _sheetMin,
              maxChildSize: _sheetInitial,
              snap: true,
              snapSizes: const [_sheetMin, _sheetInitial],
              builder: (ctx, scrollController) => Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: activeGigScreenBg(isDark),
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(24),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: isDark ? 0.4 : 0.08,
                      ),
                      blurRadius: 16,
                      offset: const Offset(0, -4),
                    ),
                  ],
                ),
                child: SafeArea(
                  top: false,
                  child: Column(
                    children: [
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onVerticalDragUpdate: (details) {
                          if (!_sheetController.isAttached) return;
                          final screenHeight = MediaQuery.of(
                            context,
                          ).size.height;
                          final newSize =
                              (_sheetController.size -
                                      details.delta.dy / screenHeight)
                                  .clamp(_sheetMin, _sheetInitial);
                          _sheetController.jumpTo(newSize);
                        },
                        onVerticalDragEnd: (details) {
                          if (!_sheetController.isAttached) return;
                          final current = _sheetController.size;
                          final mid = (_sheetMin + _sheetInitial) / 2;
                          final target = current < mid
                              ? _sheetMin
                              : _sheetInitial;
                          _sheetController.animateTo(
                            target,
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOut,
                          );
                        },
                        child: Container(
                          width: double.infinity,
                          color: Colors.transparent,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Center(
                            child: Container(
                              width: 40,
                              height: 4,
                              decoration: BoxDecoration(
                                color: isDark ? Colors.white24 : Colors.black12,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Expanded(child: scrollableFor(scrollController)),
                    ],
                  ),
                ),
              ),
            ),

            // ── Arrow-up button — only while the sheet is collapsed ───
            if (_sheetCollapsed)
              Positioned(
                right: 16,
                bottom: 24 + MediaQuery.of(context).padding.bottom,
                child: MapRoundButton(
                  icon: Icons.keyboard_arrow_up_rounded,
                  onTap: _toggleSheet,
                ),
              ),
          ],
        ),
      );
    }

    return Scaffold(
      backgroundColor: cardColor,
      appBar: AppBar(
        backgroundColor: cardColor,
        elevation: 0,
        foregroundColor: activeGigTextPrimary(isDark),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
        children: [
          // ── Title + status label ────────────────────────────────
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: activeGigTextPrimary(isDark),
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _maybeStatusAnchor(
                Text(
                  _hostSheetStatusLabel(status).toUpperCase(),
                  style: TextStyle(
                    color: kHostAccent.solid,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // ── Map: gig location (no worker yet) ─────────────────
          if (gigLocation != null) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Container(
                height: 140,
                decoration: BoxDecoration(
                  border: Border.all(color: activeGigCardBorder(isDark)),
                ),
                child: _buildMapArea(
                  liveMap: _GigTrackingMap(
                    gigLocation: gigLocation,
                    dropoffLocation: _dropoffLatLng(data),
                    workerLocation: null,
                    workerId: workerId.isNotEmpty ? workerId : null,
                    workerName: workerName.isNotEmpty ? workerName : 'Worker',
                  ),
                  primaryLabel: null,
                  secondaryLabel: null,
                  showLiveBadge: false,
                  showExpandButton: false,
                  onOpen: () => _openFullScreenTrackingMap(
                    context,
                    gigLocation: gigLocation,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (address.isNotEmpty) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.location_on_outlined,
                  size: 16,
                  color: activeGigTextMuted(isDark),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    dedupedAddress(address),
                    style: TextStyle(
                      color: activeGigTextSecondary(isDark),
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            // Delivery / errand gig: the drop-off under the pick-up.
            if (GigDropoff.fromData(_data) case final drop?) ...[
              const SizedBox(height: 6),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.flag_rounded,
                    size: 16,
                    color: activeGigTextMuted(isDark),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Drop-off: ${addressOrPlace(drop.address, drop.place).isNotEmpty ? dedupedAddress(addressOrPlace(drop.address, drop.place)) : '—'}',
                      style: TextStyle(
                        color: activeGigTextSecondary(isDark),
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 16),
          ],

          HostLocationRequestsCard(
            collection: _collection,
            gigId: widget.gigId,
            isDark: isDark,
          ),

          // ── Description ─────────────────────────────────────────
          if (_description.isNotEmpty) ...[
            GigDescriptionBlock(text: _description, accent: kHostAccent.onWhiteText),
            const SizedBox(height: 16),
          ],
          if (_petInfo != null) ...[
            _petBlock(isDark),
            const SizedBox(height: 16),
          ],

          // ── Delivery photos (pick-up → drop-off gigs; hidden until the
          // worker takes the first one) ───────────────────────────────────
          if (GigDropoff.fromData(_data) != null)
            DeliveryPhotosCard(collection: _collection, gigId: widget.gigId),

          // ── Applicants (open gig waiting for host to pick a worker) ──────
          if (acceptingMoreSlots) ...[
            _buildApplicantsSection(
              applicantsList,
              workerSlots: workerSlots,
              filledSlotCount: filledSlotCount,
              isMultiWorker: isMultiWorker,
              onCloseRemainingSlots: _closeRemainingSlots,
            ),
            const SizedBox(height: 16),
          ],

          // ── Info grid: pay / duration — boxed ───────────────────
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _HostBoxedCell(
                  label: 'PAY',
                  isDark: isDark,
                  child: RichText(
                    text: TextSpan(
                      children: [
                        TextSpan(
                          text: CurrencyFormatter.format(
                            payType == 'hourly' && hourlyRate != null
                                ? hourlyRate
                                : budget,
                            currencyCode,
                          ),
                          style: TextStyle(
                            color: kHostAccent.onWhiteText,
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        // Flat rate: amount only, plus a per-worker hint
                        // when the gig takes several workers.
                        if (payType == 'hourly' || isMultiWorker)
                        TextSpan(
                          text: payType == 'hourly' ? ' / hr' : ' / worker',
                          style: TextStyle(
                            color: activeGigTextMuted(isDark),
                            fontSize: 10,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (workDurationHours != null) ...[
                const SizedBox(width: 12),
                Expanded(
                  child: _HostBoxedCell(
                    label: 'DURATION',
                    isDark: isDark,
                    child: Text(
                      '~${_fmtDurationHours(workDurationHours)}',
                      style: TextStyle(
                        color: activeGigTextPrimary(isDark),
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),

          // ── Schedule — boxed, full width, with a calendar shortcut ──
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _hostSheetNeutralSurface(isDark),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'SCHEDULE',
                        style: TextStyle(
                          color: activeGigTextMuted(isDark),
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.4,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        scheduledDate != null
                            ? _fmtScheduleWeekday(scheduledDate)
                            : 'Flexible',
                        style: TextStyle(
                          color: activeGigTextPrimary(isDark),
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if (scheduledDate != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          'Starts at ${_fmtScheduleTimeOnly(scheduledDate)}',
                          style: TextStyle(
                            color: activeGigTextMuted(isDark),
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: activeGigCardBg(isDark),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.calendar_today_rounded,
                    size: 15,
                    color: activeGigTextMuted(isDark),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 16),

          // ── Worker (offered/completed/etc. — the active branch above
          // shows this same card for in-progress gigs; this branch
          // covers every other status, so an offered gig still shows
          // who it was offered to) ────────────────────────────────
          if (workerId.isNotEmpty) ...[
            _WorkerProfileCard(
              key: ValueKey('worker_$workerId'),
              gigId: widget.gigId,
              workerId: workerId,
              workerName: resolvedWorkerName,
              gig: _data,
            ),
            const SizedBox(height: 16),
          ],

          // ── Favorite worker (completed gigs) ────────────────────
          if (status == 'completed' && workerId.isNotEmpty) ...[
            Builder(
              builder: (_) {
                final isFavorite = _favoriteWorkerIds.contains(workerId);
                return GestureDetector(
                  onTap: () => _toggleFavoriteWorker(workerId),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      vertical: 14,
                      horizontal: 16,
                    ),
                    decoration: BoxDecoration(
                      color: isFavorite
                          ? Colors.redAccent.withValues(alpha: 0.08)
                          : isDark
                          ? Colors.white.withValues(alpha: 0.04)
                          : Colors.grey.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: isFavorite
                            ? Colors.redAccent.withValues(alpha: 0.4)
                            : activeGigCardBorder(isDark),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          isFavorite
                              ? Icons.favorite_rounded
                              : Icons.favorite_border_rounded,
                          color: isFavorite ? Colors.redAccent : kSub,
                          size: 22,
                        ),
                        const SizedBox(width: 10),
                        Text(
                          isFavorite
                              ? 'In Favorites'
                              : 'Add $resolvedWorkerName to Favorites',
                          style: TextStyle(
                            color: isFavorite
                                ? Colors.redAccent
                                : activeGigTextPrimary(isDark),
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
            const SizedBox(height: 10),
            // Rating is otherwise offered once, inline at payment
            // confirmation, and that dialog has a Skip button — this is the
            // only way back to it. Reporting had no post-completion entry
            // point at all; the worker's profile (where the flag lives) is
            // only reachable from the applicants list and the live map.
            PostGigActions(
              gigId: widget.gigId,
              gigCollection: _collection,
              gigTitle: title,
              rateeId: workerId,
              rateeName: resolvedWorkerName,
              rateeRole: RateeRole.worker,
              surface: 'completed_gig',
            ),
            const SizedBox(height: 16),
          ],

          // ── Edit gig (open/offered, nobody committed yet) ───────
          if (canEditGig(widget.gigType, _data)) ...[
            SizedBox(
              width: double.infinity,
              height: 48,
              child: OutlinedButton.icon(
                onPressed: _editGig,
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: Text(
                  widget.gigType == 'offered' ? 'Edit offer' : 'Edit gig',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: activeGigTextPrimary(isDark),
                  backgroundColor: activeGigCardBg(isDark),
                  side: BorderSide(color: activeGigCardBorder(isDark)),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],

          // ── Cancel gig ──────────────────────────────────────────
          if (showCancelGig) ...[
            SizedBox(
              width: double.infinity,
              height: 48,
              child: OutlinedButton(
                onPressed: _requestCancellation,
                style: OutlinedButton.styleFrom(
                  backgroundColor: activeGigCardBg(isDark),
                  side: BorderSide(color: activeGigCardBorder(isDark)),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: Text(
                  'Cancel gig',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: activeGigTextPrimary(isDark),
                  ),
                ),
              ),
            ),
          ],

          // ── Start New Search button (quick gigs with no match found,
          // or a multi-worker quick gig that still has open slots) ─────
          if (widget.gigType == 'quick' &&
              (status == 'no_worker' ||
                  (isMultiWorker &&
                      status == 'partially_filled' &&
                      filledSlotCount < workerSlots))) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: ElevatedButton.icon(
                onPressed: _dispatchGig,
                icon: const Icon(Icons.send_rounded, size: 18),
                label: const Text(
                  'Start New Search',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: kAmber,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),
          ],

          // ── Post Again (completed / no_worker / cancelled) — the gig is
          // done for good at this point, so reposting a fresh copy (minus
          // the schedule, which always starts blank) is the only way
          // forward ────────────────────────────────────────────────────
          if (const {
            'completed',
            'no_worker',
            'cancelled',
          }.contains(status)) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: OutlinedButton.icon(
                onPressed: _postAgain,
                icon: const Icon(Icons.replay_rounded, size: 18),
                label: const Text(
                  'Post Again',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: activeGigTextPrimary(isDark),
                  side: BorderSide(color: activeGigCardBorder(isDark)),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),
          ],

          if (createdAt != null) ...[
            const SizedBox(height: 16),
            Center(
              child: Text(
                'POSTED ${_timeAgo(createdAt.toDate()).toUpperCase()}',
                style: TextStyle(
                  color: activeGigTextMuted(isDark),
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.5,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Worker avatar marker — shared by the single-worker and multi-worker
//  tracking maps below. Split into a fetch step (network, cached per worker)
//  and a draw step (pure canvas work) so re-drawing a marker with a
//  different ring color — e.g. a multi-worker map highlighting whichever
//  worker is selected — never needs a second network round-trip.
// ─────────────────────────────────────────────────────────────────────────────
Future<ui.Image?> _fetchWorkerPhotoImage(
  String? photoUrl, {
  double targetSize = 40,
}) async {
  if (photoUrl == null || photoUrl.isEmpty) return null;
  try {
    final res = await http.get(Uri.parse(photoUrl));
    if (res.statusCode != 200) return null;
    final codec = await ui.instantiateImageCodec(
      res.bodyBytes,
      targetWidth: targetSize.toInt(),
    );
    final frame = await codec.getNextFrame();
    return frame.image;
  } catch (_) {
    return null;
  }
}

Future<BitmapDescriptor> _drawWorkerAvatarMarker({
  required ui.Image? photo,
  required String name,
  Color ringColor = Colors.white,
  double size = 40,
  double border = 5,
}) async {
  final radius = size / 2 - border;
  final center = Offset(size / 2, size / 2);

  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);

  // Ring backdrop — white by default, or a status/selection color.
  canvas.drawCircle(center, size / 2, Paint()..color = ringColor);

  if (photo != null) {
    canvas.save();
    canvas.clipPath(
      Path()..addOval(Rect.fromCircle(center: center, radius: radius)),
    );
    paintImage(
      canvas: canvas,
      rect: Rect.fromCircle(center: center, radius: radius),
      image: photo,
      fit: BoxFit.cover,
    );
    canvas.restore();
  } else {
    canvas.drawCircle(center, radius, Paint()..color = kBlue);
    final initial = name.trim().isNotEmpty ? name.trim()[0].toUpperCase() : '?';
    final pb =
        ui.ParagraphBuilder(
            ui.ParagraphStyle(
              textAlign: TextAlign.center,
              fontWeight: FontWeight.bold,
              fontSize: radius,
            ),
          )
          ..pushStyle(
            ui.TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: radius,
            ),
          )
          ..addText(initial);
    final paragraph = pb.build()..layout(ui.ParagraphConstraints(width: size));
    canvas.drawParagraph(
      paragraph,
      Offset(0, center.dy - paragraph.height / 2),
    );
  }

  final picture = recorder.endRecording();
  final img = await picture.toImage(size.toInt(), size.toInt());
  final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
  return BitmapDescriptor.bytes(byteData!.buffer.asUint8List());
}

// ─────────────────────────────────────────────────────────────────────────────
//  Map showing gig location pin + live worker pin
// ─────────────────────────────────────────────────────────────────────────────
/// The drop-off of a delivery gig doc as a map point, or null.
LatLng? _dropoffLatLng(Map<String, dynamic>? data) {
  final d = GigDropoff.fromData(data);
  return d == null ? null : LatLng(d.location.latitude, d.location.longitude);
}

/// Whether the worker on this doc is on the delivery leg (picked up).
bool _onDeliveryLeg(Map<String, dynamic>? data) {
  final status = data?['status'] as String? ?? '';
  final s = status == 'cancellation_requested'
      ? (data?['lastProgressStatus'] as String? ?? '')
      : status;
  return s == 'working';
}

/// Box / flag pin for the OSM fallback map, tip on the point.
fm.Marker _osmRoutePin(LatLng at, RoutePin pin, {bool faded = false}) =>
    fm.Marker(
      point: ll.LatLng(at.latitude, at.longitude),
      width: kRoutePinWidth,
      height: kRoutePinHeight,
      alignment: Alignment.topCenter,
      child: RoutePinMarker(pin: pin, faded: faded),
    );

/// Loads the box / flag pin icons for Google Maps, then calls [done].
void _loadRoutePins(void Function(BitmapDescriptor pickup, BitmapDescriptor dropoff) done) {
  Future.wait([routePinIcon(RoutePin.pickup), routePinIcon(RoutePin.dropoff)])
      .then((icons) => done(icons[0], icons[1]));
}

class _GigTrackingMap extends StatefulWidget {
  final LatLng gigLocation;
  // Delivery gigs: the drop-off, shown with its own pin on every leg.
  // [toDropoff] once the worker has picked up — the route then leads there
  // and the pick-up pin (gigLocation) fades.
  final LatLng? dropoffLocation;
  final bool toDropoff;
  final LatLng? workerLocation;
  final String? workerId;
  final String workerName;
  // Extra bottom inset, in logical pixels, matching how much of the map
  // the draggable bottom sheet currently covers — keeps the fitted
  // route/markers centered in the visible area instead of behind it.
  final double bottomPadding;

  const _GigTrackingMap({
    required this.gigLocation,
    this.dropoffLocation,
    this.toDropoff = false,
    this.workerLocation,
    this.workerId,
    this.workerName = 'Worker',
    this.bottomPadding = 0,
  });

  @override
  State<_GigTrackingMap> createState() => _GigTrackingMapState();
}

class _GigTrackingMapState extends State<_GigTrackingMap> {
  GoogleMapController? _googleMapController;
  bool _useGoogleMaps = true;
  final _osmController = fm.MapController();
  bool _osmMapReady = false;
  List<LatLng> _routePoints = [];
  List<ll.LatLng> _routePointsOsm = [];
  BitmapDescriptor? _workerIcon;
  String? _workerPhotoUrl;
  String? _iconBuiltForWorkerId;
  // Box / flag pins on delivery gigs (route_pins.dart).
  BitmapDescriptor? _pickupIcon;
  BitmapDescriptor? _dropoffIcon;

  @override
  void initState() {
    super.initState();
    GmsAvailability.isAvailable.then((v) {
      if (mounted) setState(() => _useGoogleMaps = v);
    });
    if (widget.workerLocation != null) {
      _fetchRoute();
    }
    _loadWorkerIcon();
    _loadRoutePins((p, d) {
      if (mounted) setState(() { _pickupIcon = p; _dropoffIcon = d; });
    });
  }

  @override
  void didUpdateWidget(_GigTrackingMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Re-center when worker location first appears or gig location changes
    if (oldWidget.workerLocation != widget.workerLocation ||
        oldWidget.gigLocation != widget.gigLocation ||
        oldWidget.bottomPadding != widget.bottomPadding) {
      _animateToCenter();
    }
    if (widget.workerLocation != null &&
        (widget.workerLocation != oldWidget.workerLocation ||
            widget.toDropoff != oldWidget.toDropoff)) {
      _fetchRoute();
    }
    if (widget.workerId != oldWidget.workerId) {
      _loadWorkerIcon();
    }
  }

  Future<void> _loadWorkerIcon() async {
    final wid = widget.workerId;
    if (wid == null || wid.isEmpty) return;
    if (_iconBuiltForWorkerId == wid) return;
    _iconBuiltForWorkerId = wid;
    String? photoUrl;
    try {
      final snap = await FirebaseFirestore.instance
          .collection('users')
          .doc(wid)
          .get();
      photoUrl = snap.data()?['photoUrl'] as String?;
    } catch (_) {}
    final photo = await _fetchWorkerPhotoImage(photoUrl);
    final icon = await _drawWorkerAvatarMarker(
      photo: photo,
      name: widget.workerName,
    );
    if (mounted && widget.workerId == wid) {
      setState(() {
        _workerPhotoUrl = photoUrl;
        _workerIcon = icon;
      });
    }
  }

  Future<void> _fetchRoute({int attempt = 0}) async {
    final worker = widget.workerLocation;
    if (worker == null) return;
    final gig = _routeTarget;
    try {
      final url = Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/'
        '${worker.longitude},${worker.latitude};${gig.longitude},${gig.latitude}'
        '?overview=full&geometries=polyline',
      );
      final res = await http.get(url);
      if (!mounted || res.statusCode != 200) {
        if (attempt < 3) {
          await Future.delayed(const Duration(seconds: 5));
          if (mounted) _fetchRoute(attempt: attempt + 1);
        }
        return;
      }
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final routes = body['routes'] as List<dynamic>?;
      if (routes == null || routes.isEmpty) return;
      final geometry =
          (routes[0] as Map<String, dynamic>)['geometry'] as String;
      final decoded = PolylinePoints()
          .decodePolyline(geometry)
          .map((p) => LatLng(p.latitude, p.longitude))
          .toList();
      if (!mounted) return;
      setState(() {
        _routePoints = decoded;
        _routePointsOsm = decoded
            .map((p) => ll.LatLng(p.latitude, p.longitude))
            .toList();
      });
    } catch (_) {
      if (attempt < 3) {
        await Future.delayed(const Duration(seconds: 5));
        if (mounted) _fetchRoute(attempt: attempt + 1);
      }
    }
  }

  /// Where the worker is heading: the drop-off once picked up, else the gig.
  LatLng get _routeTarget =>
      widget.toDropoff && widget.dropoffLocation != null
          ? widget.dropoffLocation!
          : widget.gigLocation;

  void _animateToCenter() {
    final worker = widget.workerLocation;
    if (worker == null) {
      // Only the destination is known so far — just center on it.
      if (_useGoogleMaps) {
        _googleMapController?.animateCamera(
          CameraUpdate.newLatLngZoom(widget.gigLocation, 15.0),
        );
      } else if (_osmMapReady) {
        _osmController.move(
          ll.LatLng(widget.gigLocation.latitude, widget.gigLocation.longitude),
          15.0,
        );
      }
      return;
    }

    // Both the worker and destination are known — fit the camera so both
    // stay in view instead of a fixed zoom that may crop one of them out.
    // Delivery gigs keep the drop-off in view too.
    final drop = widget.dropoffLocation;
    final swLat = [widget.gigLocation.latitude, worker.latitude, if (drop != null) drop.latitude].reduce(min);
    final swLng = [widget.gigLocation.longitude, worker.longitude, if (drop != null) drop.longitude].reduce(min);
    final neLat = [widget.gigLocation.latitude, worker.latitude, if (drop != null) drop.latitude].reduce(max);
    final neLng = [widget.gigLocation.longitude, worker.longitude, if (drop != null) drop.longitude].reduce(max);

    if (_useGoogleMaps) {
      _googleMapController?.animateCamera(
        CameraUpdate.newLatLngBounds(
          LatLngBounds(
            southwest: LatLng(swLat, swLng),
            northeast: LatLng(neLat, neLng),
          ),
          60,
        ),
      );
    } else if (_osmMapReady) {
      _osmController.fitCamera(
        fm.CameraFit.bounds(
          bounds: fm.LatLngBounds(
            ll.LatLng(swLat, swLng),
            ll.LatLng(neLat, neLng),
          ),
          padding: EdgeInsets.fromLTRB(60, 60, 60, 60 + widget.bottomPadding),
        ),
      );
    }
  }

  LatLng _computeCenter() {
    if (widget.workerLocation != null) {
      return LatLng(
        (widget.gigLocation.latitude + widget.workerLocation!.latitude) / 2,
        (widget.gigLocation.longitude + widget.workerLocation!.longitude) / 2,
      );
    }
    return widget.gigLocation;
  }

  Set<Marker> _buildGoogleMarkers() {
    final drop = widget.dropoffLocation;
    return {
      Marker(
        markerId: const MarkerId('gig_location'),
        position: widget.gigLocation,
        icon: drop != null && _pickupIcon != null
            ? _pickupIcon!
            : BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueOrange),
        anchor: const Offset(0.5, 1),
        alpha: drop != null && widget.toDropoff ? 0.45 : 1,
        infoWindow: drop == null
            ? InfoWindow.noText
            : InfoWindow(title: widget.toDropoff ? 'Pick-up (done)' : 'Pick-up'),
      ),
      if (drop != null)
        Marker(
          markerId: const MarkerId('dropoff_location'),
          position: drop,
          icon: _dropoffIcon ??
              BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueGreen),
          anchor: const Offset(0.5, 1),
          infoWindow: const InfoWindow(title: 'Drop-off'),
        ),
      if (widget.workerLocation != null)
        Marker(
          markerId: const MarkerId('worker_location'),
          position: widget.workerLocation!,
          icon:
              _workerIcon ??
              BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure),
          anchor: const Offset(0.5, 0.5),
        ),
    };
  }

  Widget _buildOsmMap() {
    final center = _computeCenter();
    final zoom = widget.workerLocation != null ? 14.0 : 15.0;
    final drop = widget.dropoffLocation;
    final osmMarkers = <fm.Marker>[
      if (drop != null) ...[
        _osmRoutePin(widget.gigLocation, RoutePin.pickup, faded: widget.toDropoff),
        _osmRoutePin(drop, RoutePin.dropoff),
      ] else
      fm.Marker(
        point: ll.LatLng(
          widget.gigLocation.latitude,
          widget.gigLocation.longitude,
        ),
        width: 32,
        height: 32,
        child: Opacity(
          opacity: drop != null && widget.toDropoff ? 0.45 : 1,
          child: Container(
            decoration: BoxDecoration(
              color: Colors.orange,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2),
              boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)],
            ),
            child: Icon(
              drop != null ? Icons.inventory_2_rounded : Icons.work_rounded,
              color: Colors.white,
              size: 16,
            ),
          ),
        ),
      ),

      if (widget.workerLocation != null)
        fm.Marker(
          point: ll.LatLng(
            widget.workerLocation!.latitude,
            widget.workerLocation!.longitude,
          ),
          width: 34,
          height: 34,
          child: _WorkerPinAvatar(
            photoUrl: _workerPhotoUrl,
            name: widget.workerName,
          ),
        ),
    ];
    return fm.FlutterMap(
      mapController: _osmController,
      options: fm.MapOptions(
        initialCenter: ll.LatLng(center.latitude, center.longitude),
        initialZoom: zoom,
        interactionOptions: const fm.InteractionOptions(
          flags:
              fm.InteractiveFlag.pinchZoom |
              fm.InteractiveFlag.doubleTapZoom |
              fm.InteractiveFlag.drag |
              fm.InteractiveFlag.flingAnimation,
        ),
        onMapReady: () {
          if (mounted) setState(() => _osmMapReady = true);
          _animateToCenter();
        },
      ),
      children: [
        fm.TileLayer(
          urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
          userAgentPackageName: 'com.giggre.mobile',
        ),
        if (_routePointsOsm.isNotEmpty)
          fm.PolylineLayer(
            polylines: [
              fm.Polyline(
                points: _routePointsOsm,
                color: kBlue,
                strokeWidth: 4,
              ),
            ],
          ),
        fm.MarkerLayer(markers: osmMarkers),
      ],
    );
  }

  @override
  void dispose() {
    _googleMapController?.dispose();
    _osmController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cardColor = Theme.of(context).cardColor;
    final center = _computeCenter();
    final initialZoom = widget.workerLocation != null ? 14.0 : 15.0;

    return Stack(
      children: [
        _useGoogleMaps
            ? GoogleMap(
                style: Theme.of(context).brightness == Brightness.dark
                    ? kDarkMapStyle
                    : null,
                onMapCreated: (controller) {
                  _googleMapController = controller;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _animateToCenter();
                  });
                },
                initialCameraPosition: CameraPosition(
                  target: center,
                  zoom: initialZoom,
                ),
                myLocationEnabled: false,
                myLocationButtonEnabled: false,
                zoomControlsEnabled: false,
                padding: EdgeInsets.only(bottom: widget.bottomPadding),
                markers: _buildGoogleMarkers(),
                polylines: _routePoints.isNotEmpty
                    ? {
                        Polyline(
                          polylineId: const PolylineId('route'),
                          points: _routePoints,
                          color: kBlue,
                          width: 4,
                        ),
                      }
                    : {},
              )
            : _buildOsmMap(),
        Positioned(
          bottom: 12,
          right: 12,
          child: GestureDetector(
            onTap: () {
              if (_useGoogleMaps) {
                _googleMapController?.animateCamera(
                  CameraUpdate.newLatLngZoom(widget.gigLocation, 15.0),
                );
              } else if (_osmMapReady) {
                _osmController.move(
                  ll.LatLng(
                    widget.gigLocation.latitude,
                    widget.gigLocation.longitude,
                  ),
                  15.0,
                );
              }
            },
            child: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: cardColor,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.18),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: const Icon(
                Icons.my_location_rounded,
                size: 18,
                color: kAmber,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Small round icon button overlaid on the tracking map (expand / close).
// ─────────────────────────────────────────────────────────────────────────────
class _MapRoundButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;

  const _MapRoundButton({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      shape: const CircleBorder(),
      elevation: 3,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(icon, size: 18, color: Colors.black87),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Worker avatar pin (OSM) — profile photo, falls back to name initial
// ─────────────────────────────────────────────────────────────────────────────
class _WorkerPinAvatar extends StatelessWidget {
  final String? photoUrl;
  final String name;
  final Color ringColor;

  const _WorkerPinAvatar({
    this.photoUrl,
    required this.name,
    this.ringColor = Colors.white,
  });

  Widget _initialsFallback() {
    final initial = name.trim().isNotEmpty ? name.trim()[0].toUpperCase() : '?';
    return Container(
      color: kBlue,
      alignment: Alignment.center,
      child: Text(
        initial,
        style: const TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.bold,
          fontSize: 14,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: ringColor, width: 2.5),
        boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)],
      ),
      child: ClipOval(
        child: (photoUrl != null && photoUrl!.isNotEmpty)
            ? Image.network(
                photoUrl!,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => _initialsFallback(),
              )
            : _initialsFallback(),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Small helpers
// ─────────────────────────────────────────────────────────────────────────────
// Gig-type accent used by the pre-selection sheet's status dot/subline —
// distinct from the gold/blue role accents above (those color the *host's*
// side of an active gig; this colors the gig's *type* before anyone's picked).
Color _gigTypeAccent(String gigType) {
  switch (gigType) {
    case 'open':
      return const Color(0xFF2B6FB5);
    case 'offered':
      return const Color(0xFF8B6FD8);
    default:
      return const Color(0xFFF0A830);
  }
}

String _gigTypeLabel(String gigType) {
  switch (gigType) {
    case 'open':
      return 'Open Gig';
    case 'offered':
      return 'Offered Gig';
    default:
      return 'Quick Gig';
  }
}

String _hostSheetStatusLabel(String status) {
  switch (status) {
    case 'scanning':
      return 'Looking for a Worker';
    case 'in_progress':
      return 'Offer Waiting';
    case 'open':
      return 'Open';
    case 'offered':
      return 'Offer Waiting';
    case 'no_worker':
      return 'No worker';
    case 'cancelled':
      return 'Cancelled';
    case 'cancellation_requested':
      return 'Cancellation requested';
    default:
      return status.isEmpty
          ? ''
          : status[0].toUpperCase() + status.substring(1).replaceAll('_', ' ');
  }
}

Color _hostSheetRowSurface(bool isDark) =>
    isDark ? Colors.white.withValues(alpha: 0.05) : const Color(0xFFFAFBFD);
Color _hostSheetNeutralSurface(bool isDark) =>
    isDark ? Colors.white.withValues(alpha: 0.06) : const Color(0xFFF1F5F9);

String _timeAgo(DateTime dt) {
  final diff = DateTime.now().difference(dt);
  if (diff.inMinutes < 1) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  return '${diff.inDays}d ago';
}

// "Fri, Jul 11 · 4:59 PM" — the SCHEDULE cell's value format.
String _fmtScheduleGrid(Timestamp ts) {
  const weekdays = ['', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = [
    '',
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  final dt = ts.toDate().toLocal();
  final h = dt.hour > 12 ? dt.hour - 12 : (dt.hour == 0 ? 12 : dt.hour);
  final m = dt.minute.toString().padLeft(2, '0');
  final period = dt.hour >= 12 ? 'PM' : 'AM';
  return '${weekdays[dt.weekday]}, ${months[dt.month]} ${dt.day} · $h:$m $period';
}

// "Wednesday, Sep 30" — full weekday name, no time (the boxed SCHEDULE
// card's date line pairs this with _fmtScheduleTimeOnly below it).
String _fmtScheduleWeekday(Timestamp ts) {
  const weekdays = [
    '',
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  const months = [
    '',
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  final dt = ts.toDate().toLocal();
  return '${weekdays[dt.weekday]}, ${months[dt.month]} ${dt.day}';
}

// "8:44 AM" — paired with _fmtScheduleWeekday above.
String _fmtScheduleTimeOnly(Timestamp ts) {
  final dt = ts.toDate().toLocal();
  final h = dt.hour > 12 ? dt.hour - 12 : (dt.hour == 0 ? 12 : dt.hour);
  final m = dt.minute.toString().padLeft(2, '0');
  final period = dt.hour >= 12 ? 'PM' : 'AM';
  return '$h:$m $period';
}

// Boxed PAY/DURATION cell used by the pre-selection sheet — a plain tinted
// card (no left icon square), matching the worker-side gig detail sheet's
// _BoxedInfoCell so both roles present these two figures the same way.
class _HostBoxedCell extends StatelessWidget {
  final String label;
  final bool isDark;
  final Widget child;
  const _HostBoxedCell({
    required this.label,
    required this.isDark,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _hostSheetNeutralSurface(isDark),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: activeGigTextMuted(isDark),
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
            ),
          ),
          const SizedBox(height: 4),
          child,
        ],
      ),
    );
  }
}

// Pay/Schedule/Location grid cell used by the pre-selection sheet.
class _InfoGridCell extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool isDark;
  final String? value;
  final Widget? child;
  const _InfoGridCell({
    required this.icon,
    required this.label,
    required this.isDark,
    this.value,
    this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: _hostSheetNeutralSurface(isDark),
            borderRadius: BorderRadius.circular(9),
          ),
          alignment: Alignment.center,
          child: Icon(icon, size: 15, color: activeGigTextMuted(isDark)),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: activeGigTextMuted(isDark),
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.4,
                ),
              ),
              const SizedBox(height: 2),
              child ??
                  Text(
                    value ?? '—',
                    style: TextStyle(
                      color: activeGigTextPrimary(isDark),
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
            ],
          ),
        ),
      ],
    );
  }
}

// Short "Fri, 4:59 PM" form used inline on the gold gig+worker card.
String _fmtScheduledShort(Timestamp ts) {
  const weekdays = ['', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final dt = ts.toDate().toLocal();
  final h = dt.hour > 12 ? dt.hour - 12 : (dt.hour == 0 ? 12 : dt.hour);
  final m = dt.minute.toString().padLeft(2, '0');
  final period = dt.hour >= 12 ? 'PM' : 'AM';
  return '${weekdays[dt.weekday]}, $h:$m $period';
}

// Host-perspective status chip label for the gold "Gig in Progress" header —
// same 6-status source of truth as gigStepFromStatus, just worded for the
// host reading about their worker instead of the worker reading about self.
/// Host copy for the end of a receiver-pays delivery, or null to use the
/// usual hostInstructionFor copy.
GigStepCopy? _receiverPaysCopy(
  GigStep step,
  DeliveryPayment? payment,
  String workerName,
  String money,
) {
  if (payment == null || !payment.receiverPays) return null;
  switch (step) {
    case GigStep.taskComplete:
      return GigStepCopy(
        'Item delivered',
        'Check the drop-off photo, then confirm the delivery. ${payment.payerLabel} pays $workerName $money cash.',
      );
    case GigStep.payment:
      return GigStepCopy(
        'Waiting for the cash',
        '$workerName is collecting $money from ${payment.payerLabel} and will confirm when paid.',
      );
    default:
      return null;
  }
}

String _hostStatusChipLabel(
  GigStep step,
  String workerName, {
  bool delivery = false,
}) {
  if (delivery) {
    final label = deliveryHostStatus(step);
    if (label != null) return label;
  }
  switch (step) {
    case GigStep.navigating:
      return "$workerName's on the way";
    case GigStep.arrived:
      return 'Worker Arrived';
    case GigStep.working:
      return 'On the Job';
    case GigStep.taskComplete:
      return 'All Done';
    case GigStep.payment:
      return 'Awaiting Payout';
    case GigStep.completed:
      return 'Completed';
  }
}

// Counts a worker's completed gigs across all three gig collections.
// quick_gigs/open_gigs store the worker under `assignedWorkerId`; offered_gigs
// stores it under `workerId` — see the field-name note on GigDetailSheet's
// `workerId` lookup above.
Future<int> _fetchWorkerCompletedCount(String workerId) async {
  final db = FirebaseFirestore.instance;
  final snaps = await Future.wait([
    db
        .collection('quick_gigs')
        .where('assignedWorkerId', isEqualTo: workerId)
        .where('status', isEqualTo: 'completed')
        .get(),
    db
        .collection('open_gigs')
        .where('assignedWorkerId', isEqualTo: workerId)
        .where('status', isEqualTo: 'completed')
        .get(),
    db
        .collection('offered_gigs')
        .where('workerId', isEqualTo: workerId)
        .where('status', isEqualTo: 'completed')
        .get(),
  ]);
  return snaps.fold<int>(0, (total, snap) => total + snap.docs.length);
}

// Verified applicants/assigned workers get a plain "Verified" badge. A
// non-verified one who still got through only did so because
// general_config/gig_visibility_rules.allowGigAccessForUnverified was on
// (see gig_map_section.dart's apply gate and quick_gig_matching_service.dart's
// candidate query) — labeled "Provisional" rather than a bare "Unverified" so
// the host reads it as an intentional, admin-controlled override rather than
// a bug letting anyone through. If the flag has since been turned back off,
// there's no cover story left, so it falls back to the plain "Unverified"
// warning. Shared by _ApplicantTile (open-gig applicant list) and
// _WorkerProfileCard (the assigned-worker card shown once any gig — quick,
// open, or offered — has an accepted worker, since quick gigs never go
// through an applicant list at all).
Widget _verificationBadge(BuildContext context, String isVerified) {
  final allowUnverified = context
      .watch<CurrentUserProvider>()
      .allowGigAccessForUnverified;
  final (label, color) = isVerified == 'verified'
      ? ('Verified', const Color(0xFF10B981))
      : allowUnverified
      ? ('Provisional', kAmber)
      : ('Unverified', Colors.redAccent);
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(4),
    ),
    child: Text(
      label,
      style: TextStyle(
        color: color,
        fontSize: 9.5,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

// ─────────────────────────────────────────────────────────────────────────────
//  Worker profile card — photo/initials avatar, rating, completed gigs
// ─────────────────────────────────────────────────────────────────────────────
class _WorkerProfileCard extends StatefulWidget {
  final String gigId;
  final String workerId;
  final String workerName;

  /// The gig doc — on delivery gigs the card also shows the worker's vehicle.
  final Map<String, dynamic>? gig;

  const _WorkerProfileCard({
    super.key,
    required this.gigId,
    required this.workerId,
    required this.workerName,
    this.gig,
  });

  @override
  State<_WorkerProfileCard> createState() => _WorkerProfileCardState();
}

class _WorkerProfileCardState extends State<_WorkerProfileCard> {
  String? _photoUrl;
  RatingSummary _summary = RatingSummary.empty;
  int _completedGigs = 0;
  String _isVerified = 'unverified';
  VehicleInfo? _vehicle;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_WorkerProfileCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.workerId != widget.workerId) _load();
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final results = await Future.wait([
        FirebaseFirestore.instance
            .collection('users')
            .doc(widget.workerId)
            .get(),
        _fetchWorkerCompletedCount(widget.workerId),
        RouteGigRules.instance
            .gigNeedsVehicle(widget.gig)
            .catchError((_) => false),
      ]);
      if (!mounted) return;
      final showVehicle = results[2] as bool;
      final userSnap = results[0] as DocumentSnapshot<Map<String, dynamic>>;
      final completed = results[1] as int;
      final data = userSnap.data();
      setState(() {
        _photoUrl = data?['photoUrl'] as String?;
        _summary = RatingSummary.fromUserData(data, RateeRole.worker);
        _completedGigs = completed;
        _isVerified = data?['isVerified'] as String? ?? 'unverified';
        _vehicle = showVehicle ? VehicleInfo.fromUser(data) : null;
        _loading = false;
      });
    } catch (e) {
      debugPrint('[WorkerProfileCard] load error: $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  // "Red Honda Click · ABC 1234" with the vehicle icon — tap for the photo.
  Widget _vehicleLine(BuildContext context, VehicleInfo v, bool isDark) {
    final line = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(v.type.icon, size: 13, color: activeGigTextMuted(isDark)),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            v.summary,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: activeGigTextPrimary(isDark),
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (v.gallery.isNotEmpty) ...[
          const SizedBox(width: 4),
          Icon(Icons.photo_outlined, size: 13, color: kHostAccent.solid),
        ],
      ],
    );
    if (v.gallery.isEmpty) return line;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => showDialog<void>(
        context: context,
        builder: (ctx) => Dialog(
          clipBehavior: Clip.antiAlias,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _VehicleGallery(shots: v.gallery),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 2),
                child: Text(
                  v.summary,
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w700),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(v.type.label,
                    style: TextStyle(color: kSub, fontSize: 13)),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Close'),
                ),
              ),
            ],
          ),
        ),
      ),
      child: line,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _ProfileAvatar(photoUrl: _photoUrl, name: widget.workerName, size: 42),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.workerName,
                style: TextStyle(
                  color: activeGigTextPrimary(isDark),
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (!_loading) ...[
                const SizedBox(height: 2),
                _verificationBadge(context, _isVerified),
              ],
              const SizedBox(height: 2),
              if (_loading)
                const SizedBox(
                  height: 12,
                  width: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: kAmber,
                  ),
                )
              else
                Text(
                  '★ ${_summary.label} · $_completedGigs gigs done',
                  style: TextStyle(
                    color: activeGigTextMuted(isDark),
                    fontSize: 10.5,
                  ),
                ),
              if (_vehicle != null) ...[
                const SizedBox(height: 4),
                _vehicleLine(context, _vehicle!, isDark),
              ],
            ],
          ),
        ),
        PartyActionCircle(
          bg: kHostAccent.solid.withValues(alpha: 0.12),
          child: CallUserAction(
            callType: CallType.voice,
            targetUserId: widget.workerId,
            targetUserName: widget.workerName,
            iconColor: kHostAccent.solid,
            gigId: widget.gigId,
            viewerIsWorker: false,
          ),
        ),
        const SizedBox(width: 8),
        PartyActionCircle(
          bg: kHostAccent.solid.withValues(alpha: 0.12),
          child: CallUserAction(
            callType: CallType.video,
            targetUserId: widget.workerId,
            targetUserName: widget.workerName,
            iconColor: kHostAccent.solid,
            gigId: widget.gigId,
            viewerIsWorker: false,
          ),
        ),
        const SizedBox(width: 8),
        PartyActionCircle(
          bg: kHostAccent.solid,
          child: GigChatAction(
            gigId: widget.gigId,
            targetUserId: widget.workerId,
            targetUserName: widget.workerName,
            iconColor: Colors.white,
            viewerIsWorker: false,
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Profile avatar — worker's photo, falls back to their name's initial
// ─────────────────────────────────────────────────────────────────────────────
class _ProfileAvatar extends StatelessWidget {
  final String? photoUrl;
  final String name;
  final double size;

  const _ProfileAvatar({
    required this.photoUrl,
    required this.name,
    required this.size,
  });

  Widget _initialsFallback() {
    final initial = name.trim().isNotEmpty ? name.trim()[0].toUpperCase() : '?';
    return Container(
      decoration: const BoxDecoration(color: kBlue, shape: BoxShape.circle),
      alignment: Alignment.center,
      child: Text(
        initial,
        style: TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.bold,
          fontSize: size * 0.4,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final url = photoUrl;
    return ClipOval(
      child: SizedBox(
        width: size,
        height: size,
        child: (url != null && url.isNotEmpty)
            ? Image.network(
                url,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => _initialsFallback(),
              )
            : _initialsFallback(),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Applicant tile — shown in the Applicants list before a worker is chosen.
//  Surfaces rating + completed-gigs so the host can compare candidates.
// ─────────────────────────────────────────────────────────────────────────────
class _ApplicantTile extends StatefulWidget {
  final String workerId;
  final String workerName;
  final Color accentColor;
  final VoidCallback onSelect;
  final VoidCallback onViewProfile;

  const _ApplicantTile({
    super.key,
    required this.workerId,
    required this.workerName,
    required this.accentColor,
    required this.onSelect,
    required this.onViewProfile,
  });

  @override
  State<_ApplicantTile> createState() => _ApplicantTileState();
}

class _ApplicantTileState extends State<_ApplicantTile> {
  String? _photoUrl;
  RatingSummary _summary = RatingSummary.empty;
  int _completedGigs = 0;
  String _isVerified = 'unverified';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (widget.workerId.isEmpty) {
      setState(() => _loading = false);
      return;
    }
    try {
      final results = await Future.wait([
        FirebaseFirestore.instance
            .collection('users')
            .doc(widget.workerId)
            .get(),
        _fetchWorkerCompletedCount(widget.workerId),
      ]);
      if (!mounted) return;
      final userSnap = results[0] as DocumentSnapshot<Map<String, dynamic>>;
      final completed = results[1] as int;
      final data = userSnap.data();
      setState(() {
        _photoUrl = data?['photoUrl'] as String?;
        _summary = RatingSummary.fromUserData(data, RateeRole.worker);
        _completedGigs = completed;
        _isVerified = data?['isVerified'] as String? ?? 'unverified';
        _loading = false;
      });
    } catch (e) {
      debugPrint('[ApplicantTile] load error: $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = activeGigTextPrimary(isDark);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: _hostSheetRowSurface(isDark),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: activeGigCardBorder(isDark)),
      ),
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onViewProfile,
              child: Row(
                children: [
                  _ProfileAvatar(
                    photoUrl: _photoUrl,
                    name: widget.workerName,
                    size: 38,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.workerName,
                          style: TextStyle(
                            color: onSurface,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (!_loading) ...[
                          const SizedBox(height: 3),
                          _verificationBadge(context, _isVerified),
                        ],
                        const SizedBox(height: 3),
                        if (_loading)
                          SizedBox(
                            height: 11,
                            width: 11,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: kHostAccent.solid,
                            ),
                          )
                        else
                          RichText(
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            text: TextSpan(
                              style: TextStyle(
                                color: activeGigTextMuted(isDark),
                                fontSize: 10.5,
                              ),
                              children: [
                                TextSpan(
                                  text: '★ ',
                                  style: TextStyle(color: kGoldText),
                                ),
                                TextSpan(
                                  text:
                                      '${_summary.label} · $_completedGigs gigs done',
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            height: 32,
            child: ElevatedButton(
              onPressed: widget.onSelect,
              style: ElevatedButton.styleFrom(
                backgroundColor: widget.accentColor,
                foregroundColor: Colors.white,
                elevation: 0,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.check_rounded, size: 14, color: Colors.white),
                  SizedBox(width: 4),
                  Text(
                    'Select',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Multi-worker section — one independent card per worker slot, each with
//  its own live tracking map and its own "Mark Complete & Pay" action.
// ─────────────────────────────────────────────────────────────────────────────
// A worker is only worth putting on the shared map / offering a route to
// while they're actually en route or on-site — mirrors the old per-card
// `showMap` gate this replaces.
bool _workerIsTrackable(String status) => !const [
  'completed',
  'declined',
  'cancelled',
  'in_progress',
  'offered',
  // A worker with a pending cancellation request is coming off the gig one
  // way or another — pull them off the shared map immediately instead of
  // waiting for admin to actually approve it.
  'cancellation_requested',
].contains(status);

Color _workerStatusColor(String status) {
  switch (status) {
    case 'completed':
      return kActiveGigSuccessGreen;
    case 'declined':
    case 'cancelled':
    case 'no_worker':
      return kActiveGigDestructiveRed;
    case 'task_complete':
    case 'payment':
    case 'in_progress':
    case 'offered':
    case 'cancellation_requested':
      return kAmber;
    default:
      return kHostAccent.solid;
  }
}

String _workerStatusLabel(String status, {bool delivery = false}) {
  // Only the four statuses with delivery wording — gigStepFromStatus maps
  // anything unknown (offered, in_progress…) to navigating.
  if (delivery &&
      const {'navigating', 'arrived', 'working', 'task_complete'}.contains(status)) {
    final label = deliveryHostStatus(gigStepFromStatus(status));
    if (label != null) return label;
  }
  switch (status) {
    case 'in_progress':
      return 'Offer Waiting';
    case 'offered':
      return 'Offer Waiting';
    case 'navigating':
      return "Worker's on the Way";
    case 'arrived':
      return 'Worker Arrived';
    case 'working':
      return 'On the Job';
    case 'task_complete':
      return 'All Done';
    case 'payment':
      return 'Awaiting Payout';
    case 'completed':
      return 'Completed';
    case 'declined':
      return 'Declined';
    case 'cancelled':
      return 'Cancelled';
    case 'cancellation_requested':
      return 'Cancellation requested';
    default:
      return status;
  }
}

// Host-side reading of a pending slot cancellation's requester. Legacy
// entries without `requestedBy` read as the worker's, the only case that
// existed before hosts could request.
String _slotCancellationRequesterLabel(WorkerSlotModel worker) {
  switch (worker.cancellationRequestedBy) {
    case kCancelRequesterHost:
      return 'Cancellation requested by you';
    case 'system':
      return 'Cancellation requested automatically';
    default:
      return 'Cancellation requested by the worker';
  }
}

typedef _MapAreaBuilder =
    Widget Function({
      required Widget liveMap,
      required String? primaryLabel,
      required String? secondaryLabel,
      required bool showLiveBadge,
      required VoidCallback onOpen,
    });

class _MultiWorkerSection extends StatefulWidget {
  final String gigId;
  // Pick-up → drop-off gig: worker statuses read "Delivering" etc.
  final bool isDelivery;
  final LatLng? dropoffLocation;
  final String gigCollection;
  final String gigTitle;
  final LatLng? gigLocation;
  final int workerSlots;
  final int filledSlotCount;
  final void Function(WorkerSlotModel) onMarkPaid;
  final void Function(WorkerSlotModel) onRequestCancellation;
  // Shared with the parent sheet so the live map here is gated by the same
  // entrance/resize state — see _GigDetailSheetState._buildMapArea.
  final _MapAreaBuilder buildMapArea;
  // False when the parent already shows a full-bleed map of its own (the
  // map-at-top active-gig layout) — this section's own embedded map card
  // would just be a redundant second copy of the same live worker pins.
  final bool showEmbeddedMap;
  // When the parent owns a full-bleed map of its own, worker-card taps
  // need to select on THAT map instead of this section's own (hidden)
  // one — passing these makes selection controlled from outside rather
  // than tracked in this State's own _selectedWorkerId.
  final String? selectedWorkerId;
  final ValueChanged<String>? onSelectWorker;

  const _MultiWorkerSection({
    this.isDelivery = false,
    this.dropoffLocation,
    required this.gigId,
    required this.gigCollection,
    required this.gigTitle,
    required this.gigLocation,
    required this.workerSlots,
    required this.filledSlotCount,
    required this.onMarkPaid,
    required this.onRequestCancellation,
    required this.buildMapArea,
    this.showEmbeddedMap = true,
    this.selectedWorkerId,
    this.onSelectWorker,
  });

  @override
  State<_MultiWorkerSection> createState() => _MultiWorkerSectionState();
}

class _MultiWorkerSectionState extends State<_MultiWorkerSection> {
  // Which worker's route is drawn on the shared map — at most one at a time
  // so N workers never turns into N crisscrossing polylines. Tapping a
  // worker's card again clears it. Only used when the parent doesn't
  // control selection itself (widget.onSelectWorker == null).
  String? _selectedWorkerId;

  void _toggleSelection(String id, String? effectiveSelectedId) {
    final onSelectWorker = widget.onSelectWorker;
    if (onSelectWorker != null) {
      onSelectWorker(id);
    } else {
      setState(() => _selectedWorkerId = effectiveSelectedId == id ? null : id);
    }
  }

  void _openFullScreenTrackingMap(BuildContext context) {
    final gigLocation = widget.gigLocation;
    if (gigLocation == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        // Local, ephemeral UI-only state (selected worker + whether the
        // avatar list is shown) — this closure runs once per route push, so
        // it behaves like instance state for the lifetime of this
        // full-screen view without needing a dedicated StatefulWidget.
        // Selection is deliberately its own local variable rather than
        // reusing _selectedWorkerId: StatefulBuilder's setState only
        // rebuilds this pushed route, not the embedded card behind it (a
        // separate route in the Navigator stack), so writing to the outer
        // field via the outer setState never repainted anything here —
        // that was the "tapping does nothing" bug.
        builder: (ctx) {
          bool workerListVisible = true;
          String? selectedWorkerId = widget.onSelectWorker != null
              ? widget.selectedWorkerId
              : _selectedWorkerId;
          return Scaffold(
            backgroundColor: Colors.black,
            body: SafeArea(
              child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                // Own live stream so the full-screen map keeps tracking every
                // worker while open, instead of a one-time snapshot from the
                // embedded card.
                stream: workersRef(
                  widget.gigCollection,
                  widget.gigId,
                ).snapshots(),
                builder: (context, snap) {
                  final liveWorkers = (snap.data?.docs ?? const [])
                      .map((d) => WorkerSlotModel.fromDoc(d))
                      .where(
                        (w) =>
                            w.workerLocation != null &&
                            _workerIsTrackable(w.status),
                      )
                      .toList();
                  return StatefulBuilder(
                    builder: (context, setLocalState) {
                      final effectiveSelectedId =
                          liveWorkers.any((w) => w.workerId == selectedWorkerId)
                          ? selectedWorkerId
                          : null;
                      void selectWorker(String id) => setLocalState(
                        () => selectedWorkerId = selectedWorkerId == id
                            ? null
                            : id,
                      );
                      return Stack(
                        children: [
                          Positioned.fill(
                            child: _MultiWorkerTrackingMap(
                              gigLocation: gigLocation,
                              dropoffLocation: widget.dropoffLocation,
                              workers: liveWorkers,
                              selectedWorkerId: effectiveSelectedId,
                              onWorkerTap: selectWorker,
                            ),
                          ),
                          Positioned(
                            top: 12,
                            left: 12,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _MapRoundButton(
                                  icon: Icons.close_rounded,
                                  onTap: () => Navigator.of(ctx).pop(),
                                ),
                                const SizedBox(height: 10),
                                _MapRoundButton(
                                  icon: workerListVisible
                                      ? Icons.groups_rounded
                                      : Icons.groups_outlined,
                                  onTap: () => setLocalState(
                                    () =>
                                        workerListVisible = !workerListVisible,
                                  ),
                                ),
                                if (workerListVisible) ...[
                                  const SizedBox(height: 10),
                                  _WorkerAvatarColumn(
                                    workers: liveWorkers,
                                    selectedWorkerId: effectiveSelectedId,
                                    onTap: selectWorker,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              'Workers',
              style: TextStyle(
                color: activeGigTextPrimary(isDark),
                fontSize: 14,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: kHostAccent.solid.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '${widget.filledSlotCount} / ${widget.workerSlots}',
                style: TextStyle(
                  color: kHostAccent.onWhiteText,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: workersRef(widget.gigCollection, widget.gigId).snapshots(),
          builder: (context, snap) {
            if (!snap.hasData) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: SkeletonList(count: 2, padding: EdgeInsets.zero),
              );
            }
            // Cancelled slots are done — the cancelled worker's own device
            // normally deletes its doc once it processes the cancellation,
            // but that depends on their app being open. Filter cancelled
            // slots out of this render too, so the host's list doesn't wait
            // on that to happen.
            final slotData = [
              for (final d in snap.data!.docs) {'workerId': d.id, ...d.data()},
            ];
            // "Worker 1/2/3…" — names alone don't tell the host which slot is
            // which, and the cards are listed in that same order.
            final numbers = workerSlotNumbers(slotData);
            int orderOf(String id) => numbers[id] ?? numbers.length + 1;
            final workers =
                snap.data!.docs
                    .map((d) => WorkerSlotModel.fromDoc(d))
                    .where((w) => w.status != 'cancelled')
                    .toList()
                  ..sort((a, b) {
                    final byNumber = orderOf(
                      a.workerId,
                    ).compareTo(orderOf(b.workerId));
                    return byNumber != 0
                        ? byNumber
                        : a.workerName.compareTo(b.workerName);
                  });
            // …but still tell the host who left and on whose request.
            final released = releasedWorkersFor(slotData);
            final releasedNotices = [
              for (final r in released) ...[
                _ReleasedWorkerNotice(worker: r, number: numbers[r.workerId]),
                const SizedBox(height: 8),
              ],
            ];
            if (workers.isEmpty) {
              return Column(
                children: [
                  ...releasedNotices,
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: _hostSheetRowSurface(isDark),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: activeGigCardBorder(isDark)),
                    ),
                    child: Text(
                      'No workers assigned yet',
                      style: TextStyle(
                        color: activeGigTextMuted(isDark),
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              );
            }
            final trackableWorkers = workers
                .where(
                  (w) =>
                      w.workerLocation != null && _workerIsTrackable(w.status),
                )
                .toList();
            // Selection may point at a worker who's since gone terminal
            // (paid/declined/cancelled) — treat it as cleared for this
            // render rather than pointing the map at a stale route; the
            // field itself is only ever written via setState in onTap.
            final rawSelectedId = widget.onSelectWorker != null
                ? widget.selectedWorkerId
                : _selectedWorkerId;
            final effectiveSelectedId =
                trackableWorkers.any((w) => w.workerId == rawSelectedId)
                ? rawSelectedId
                : null;
            return Column(
              children: [
                ...releasedNotices,
                if (widget.showEmbeddedMap &&
                    widget.gigLocation != null &&
                    trackableWorkers.isNotEmpty) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: SizedBox(
                      height: 180,
                      child: widget.buildMapArea(
                        liveMap: _MultiWorkerTrackingMap(
                          gigLocation: widget.gigLocation!,
                          dropoffLocation: widget.dropoffLocation,
                          workers: trackableWorkers,
                          selectedWorkerId: effectiveSelectedId,
                          onWorkerTap: (id) =>
                              _toggleSelection(id, effectiveSelectedId),
                        ),
                        primaryLabel: null,
                        secondaryLabel: null,
                        showLiveBadge: false,
                        onOpen: () => _openFullScreenTrackingMap(context),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                ...workers.map((w) {
                  final isTrackable =
                      w.workerLocation != null && _workerIsTrackable(w.status);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _WorkerSlotCard(
                      key: ValueKey('slot_${w.workerId}'),
                      worker: w,
                      number: numbers[w.workerId],
                      gigId: widget.gigId,
                      gigCollection: widget.gigCollection,
                      gigTitle: widget.gigTitle,
                      isDelivery: widget.isDelivery,
                      isSelected: w.workerId == effectiveSelectedId,
                      isTrackable: isTrackable,
                      onTap: isTrackable
                          ? () => _toggleSelection(
                              w.workerId,
                              effectiveSelectedId,
                            )
                          : null,
                      onMarkPaid: () => widget.onMarkPaid(w),
                      onRequestCancellation: () =>
                          widget.onRequestCancellation(w),
                    ),
                  );
                }),
              ],
            );
          },
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Worker avatar column — the full-screen tracking map's toggleable worker
//  list, stacked vertically under the toggle button in the top-left corner.
//  Deliberately just avatars (no name/rate/status), since the full detail
//  already lives in the card list below the embedded map; tapping an avatar
//  here selects that worker exactly like tapping their marker or card does,
//  drawing their route on the map.
// ─────────────────────────────────────────────────────────────────────────────
class _WorkerAvatarColumn extends StatefulWidget {
  final List<WorkerSlotModel> workers;
  final String? selectedWorkerId;
  final ValueChanged<String> onTap;

  const _WorkerAvatarColumn({
    required this.workers,
    required this.selectedWorkerId,
    required this.onTap,
  });

  @override
  State<_WorkerAvatarColumn> createState() => _WorkerAvatarColumnState();
}

class _WorkerAvatarColumnState extends State<_WorkerAvatarColumn> {
  final Map<String, String?> _photoUrls = {};
  final Set<String> _loading = {};

  @override
  void initState() {
    super.initState();
    _ensurePhotos();
  }

  @override
  void didUpdateWidget(_WorkerAvatarColumn oldWidget) {
    super.didUpdateWidget(oldWidget);
    _ensurePhotos();
  }

  void _ensurePhotos() {
    for (final w in widget.workers) {
      if (_photoUrls.containsKey(w.workerId) || _loading.contains(w.workerId)) {
        continue;
      }
      _loading.add(w.workerId);
      FirebaseFirestore.instance
          .collection('users')
          .doc(w.workerId)
          .get()
          .then((snap) {
            _loading.remove(w.workerId);
            if (!mounted) return;
            setState(
              () =>
                  _photoUrls[w.workerId] = snap.data()?['photoUrl'] as String?,
            );
          })
          .catchError((_) {
            _loading.remove(w.workerId);
          });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.workers.isEmpty) return const SizedBox.shrink();
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 260),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final w in widget.workers)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: GestureDetector(
                  onTap: () => widget.onTap(w.workerId),
                  child: SizedBox(
                    width: 40,
                    height: 40,
                    child: _WorkerPinAvatar(
                      photoUrl: _photoUrls[w.workerId],
                      name: w.workerName,
                      ringColor: w.workerId == widget.selectedWorkerId
                          ? kBlue
                          : Colors.white,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// One line per worker who has come off the gig, in place of their card —
// says who asked, since either side can drop a slot.
class _ReleasedWorkerNotice extends StatelessWidget {
  final ReleasedWorker worker;

  /// Same "Worker N" the card showed (workerSlotNumbers); null if unknown.
  final int? number;

  const _ReleasedWorkerNotice({required this.worker, required this.number});

  // Auto-approval keeps the original requester, so this is always the host
  // or the worker; 'system' is only ever the no-worker-selected auto-cancel,
  // which has no worker to release, and is covered just in case.
  String get _label {
    final who = number != null ? 'Worker $number' : 'The worker';
    switch (worker.requestedBy) {
      case kCancelRequesterHost:
        return '$who is no longer continuing · you requested the cancellation';
      case 'system':
        return '$who is no longer continuing · cancelled automatically';
      default:
        return '$who is no longer continuing · they requested the cancellation';
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: kActiveGigDestructiveRed.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: kActiveGigDestructiveRed.withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.person_off_outlined,
            size: 16,
            color: kActiveGigDestructiveRed,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _label,
              style: TextStyle(
                color: activeGigTextPrimary(isDark),
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _WorkerSlotCard extends StatelessWidget {
  final WorkerSlotModel worker;

  /// "Worker N" position on the gig (workerSlotNumbers); null if unknown.
  final int? number;

  // Taken from the section rather than off the slot doc: `gigId`/
  // `gigCollection` are denormalised onto the slot and default to '' when
  // missing, and an empty gig path would make the rating unwritable.
  final String gigId;
  final String gigCollection;
  final String gigTitle;
  final bool isDelivery;
  final bool isSelected;
  final bool isTrackable;
  final VoidCallback? onTap;
  final VoidCallback onMarkPaid;
  final VoidCallback onRequestCancellation;

  const _WorkerSlotCard({
    this.isDelivery = false,
    super.key,
    required this.worker,
    required this.number,
    required this.gigId,
    required this.gigCollection,
    required this.gigTitle,
    required this.isSelected,
    required this.isTrackable,
    required this.onTap,
    required this.onMarkPaid,
    required this.onRequestCancellation,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isCompleted = worker.status == 'completed';
    final isWorking = worker.status == 'working';
    // Once wrapped up, show what was actually paid — not the posted rate,
    // which for hourly gigs is just the per-hour figure, not the total.
    final displayAmount = isCompleted
        ? (worker.finalAmount ?? worker.adjustedAmount ?? worker.rate)
        : worker.rate;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(kActiveGigCardRadius),
      child: Container(
        decoration: BoxDecoration(
          color: activeGigCardBg(isDark),
          borderRadius: BorderRadius.circular(kActiveGigCardRadius),
          border: Border.all(
            color: isSelected ? kHostAccent.solid : activeGigCardBorder(isDark),
            width: isSelected ? 2 : 1,
          ),
        ),
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (number != null) ...[
              Text(
                'WORKER $number',
                style: TextStyle(
                  color: activeGigTextMuted(isDark),
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.6,
                ),
              ),
              const SizedBox(height: 4),
            ],
            Row(
              children: [
                if (isTrackable) ...[
                  Icon(
                    Icons.location_on_rounded,
                    size: 15,
                    color: isSelected
                        ? kHostAccent.solid
                        : activeGigTextMuted(isDark),
                  ),
                  const SizedBox(width: 4),
                ],
                Expanded(
                  child: Text(
                    worker.workerName,
                    style: TextStyle(
                      color: activeGigTextPrimary(isDark),
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (isCompleted) ...[
                  const SizedBox(width: 8),
                  Text(
                    CurrencyFormatter.format(
                      displayAmount,
                      worker.currencyCode,
                    ),
                    style: TextStyle(
                      color: kHostAccent.onWhiteText,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: _workerStatusColor(
                      worker.status,
                    ).withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _workerStatusLabel(worker.status, delivery: isDelivery),
                    style: TextStyle(
                      color: _workerStatusColor(worker.status),
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            // Either side can ask to drop a slot, and the badge alone doesn't
            // say which — the host needs to know whether this is their own
            // request or the worker walking off.
            if (worker.status == 'cancellation_requested') ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(
                    Icons.hourglass_top_rounded,
                    size: 14,
                    color: kAmber,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _slotCancellationRequesterLabel(worker),
                      style: TextStyle(
                        color: kAmberText,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (isWorking && worker.workStartedAt != null) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(
                    Icons.hourglass_bottom_rounded,
                    size: 13,
                    color: activeGigTextMuted(isDark),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'On the job — ',
                    style: TextStyle(
                      color: activeGigTextMuted(isDark),
                      fontSize: 11.5,
                    ),
                  ),
                  LiveWorkDuration(
                    startedAt: worker.workStartedAt!,
                    color: kAmber,
                  ),
                ],
              ),
            ] else if (worker.durationSeconds != null &&
                worker.durationSeconds! > 0) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(
                    Icons.hourglass_bottom_rounded,
                    size: 13,
                    color: activeGigTextMuted(isDark),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'Worked ${fmtWorkDuration(worker.durationSeconds!)}',
                    style: TextStyle(
                      color: activeGigTextMuted(isDark),
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ],
            // Each slot is paid and rated on its own, so the offer to rate
            // a worker whose rating was skipped belongs here rather than on
            // the gig as a whole — the gig doc has no single counterparty.
            if (worker.status == 'completed') ...[
              const SizedBox(height: 10),
              PostGigActions(
                gigId: gigId,
                gigCollection: gigCollection,
                gigTitle: gigTitle,
                rateeId: worker.workerId,
                rateeName: worker.workerName,
                rateeRole: RateeRole.worker,
                slotWorkerId: worker.workerId,
                surface: 'completed_gig',
                compact: true,
              ),
            ],
            if (worker.status == 'task_complete') ...[
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                height: 40,
                child: ElevatedButton(
                  onPressed: onMarkPaid,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: kHostAccent.solid,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text(
                    'Mark Complete & Pay',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
            // Dropping one worker is its own action — cancelling the gig
            // from the section below asks admin to release every slot.
            if (kHostCancellableSlotStatuses.contains(worker.status)) ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                height: 36,
                child: OutlinedButton.icon(
                  onPressed: onRequestCancellation,
                  icon: const Icon(Icons.cancel_outlined, size: 15),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: kActiveGigDestructiveRed,
                    side: BorderSide(
                      color: kActiveGigDestructiveRed.withValues(alpha: 0.4),
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  label: const Text(
                    'Request Cancellation',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Multi-worker tracking map — one shared map for the whole gig instead of
//  a live GoogleMap per worker card (N workers previously meant N native map
//  instances all showing roughly the same area). Every trackable worker gets
//  a status-colored pin; only the tapped/selected worker gets a route drawn,
//  so many workers never turns into a tangle of crisscrossing polylines.
// ─────────────────────────────────────────────────────────────────────────────
class _MultiWorkerTrackingMap extends StatefulWidget {
  final LatLng gigLocation;
  // Delivery gigs: drop-off pin alongside the pick-up (gigLocation).
  final LatLng? dropoffLocation;
  final List<WorkerSlotModel> workers; // pre-filtered to trackable + located
  final String? selectedWorkerId;
  final ValueChanged<String> onWorkerTap;
  // Extra bottom inset, in logical pixels, matching how much of the map
  // the draggable bottom sheet currently covers — keeps the fitted
  // worker pins centered in the visible area instead of behind it.
  final double bottomPadding;

  const _MultiWorkerTrackingMap({
    required this.gigLocation,
    this.dropoffLocation,
    required this.workers,
    required this.selectedWorkerId,
    required this.onWorkerTap,
    this.bottomPadding = 0,
  });

  @override
  State<_MultiWorkerTrackingMap> createState() =>
      _MultiWorkerTrackingMapState();
}

class _MultiWorkerTrackingMapState extends State<_MultiWorkerTrackingMap> {
  GoogleMapController? _googleMapController;
  BitmapDescriptor? _pickupIcon;
  BitmapDescriptor? _dropoffIcon;
  bool _useGoogleMaps = true;
  final _osmController = fm.MapController();
  bool _osmMapReady = false;
  List<LatLng> _routePoints = [];
  List<ll.LatLng> _routePointsOsm = [];
  String? _routeForWorkerId;
  bool _didInitialFit = false;

  // Per-worker avatar marker state. The decoded photo is cached separately
  // from the rendered bitmap so re-drawing a marker with a different ring
  // color (e.g. when the selected worker changes) never re-fetches the
  // photo over the network — only the cheap canvas redraw reruns.
  final Map<String, String?> _photoUrls = {};
  final Map<String, ui.Image?> _photoImages = {};
  final Map<String, BitmapDescriptor> _icons = {};
  final Set<String> _loadingWorkerIds = {};

  @override
  void initState() {
    super.initState();
    GmsAvailability.isAvailable.then((v) {
      if (mounted) setState(() => _useGoogleMaps = v);
    });
    _maybeFetchRoute();
    _ensureWorkerIcons();
    _loadRoutePins((p, d) {
      if (mounted) setState(() { _pickupIcon = p; _dropoffIcon = d; });
    });
  }

  @override
  void didUpdateWidget(_MultiWorkerTrackingMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedWorkerId != widget.selectedWorkerId) {
      _maybeFetchRoute();
      _animateToSelection();
      _redrawIconRing(oldWidget.selectedWorkerId);
      _redrawIconRing(widget.selectedWorkerId);
    }
    if (oldWidget.bottomPadding != widget.bottomPadding) {
      _animateToSelection();
    }
    _ensureWorkerIcons();
  }

  // Photo URLs for every worker still missing an icon come from one query
  // (per 30 workers) instead of one per worker.
  Future<void> _ensureWorkerIcons() async {
    final todo = [
      for (final w in widget.workers)
        if (!_icons.containsKey(w.workerId) &&
            !_loadingWorkerIds.contains(w.workerId))
          w,
    ];
    if (todo.isEmpty) return;
    _loadingWorkerIds.addAll(todo.map((w) => w.workerId));
    Map<String, DocumentSnapshot<Map<String, dynamic>>> users = const {};
    try {
      users = await BatchReads.byId(
        FirebaseFirestore.instance.collection('users'),
        todo.map((w) => w.workerId),
      );
    } catch (_) {}
    for (final w in todo) {
      _loadWorkerIcon(w, users[w.workerId]?.data()?['photoUrl'] as String?);
    }
  }

  Future<void> _loadWorkerIcon(WorkerSlotModel w, String? photoUrl) async {
    final photo = await _fetchWorkerPhotoImage(photoUrl);
    _loadingWorkerIds.remove(w.workerId);
    if (!mounted) return;
    _photoUrls[w.workerId] = photoUrl;
    _photoImages[w.workerId] = photo;
    final icon = await _drawWorkerAvatarMarker(
      photo: photo,
      name: w.workerName,
      ringColor: w.workerId == widget.selectedWorkerId ? kBlue : Colors.white,
    );
    if (mounted) setState(() => _icons[w.workerId] = icon);
  }

  Future<void> _redrawIconRing(String? workerId) async {
    if (workerId == null || !_photoImages.containsKey(workerId)) return;
    final match = widget.workers.where((w) => w.workerId == workerId);
    final name = match.isNotEmpty ? match.first.workerName : '';
    final icon = await _drawWorkerAvatarMarker(
      photo: _photoImages[workerId],
      name: name,
      ringColor: workerId == widget.selectedWorkerId ? kBlue : Colors.white,
    );
    if (mounted) setState(() => _icons[workerId] = icon);
  }

  WorkerSlotModel? get _selectedWorker {
    final id = widget.selectedWorkerId;
    if (id == null) return null;
    for (final w in widget.workers) {
      if (w.workerId == id) return w;
    }
    return null;
  }

  Future<void> _maybeFetchRoute({int attempt = 0}) async {
    final worker = _selectedWorker;
    final geo = worker?.workerLocation;
    if (worker == null || geo == null) {
      if (mounted) {
        setState(() {
          _routePoints = [];
          _routePointsOsm = [];
          _routeForWorkerId = null;
        });
      }
      return;
    }
    _routeForWorkerId = worker.workerId;
    final workerLatLng = LatLng(geo.latitude, geo.longitude);
    try {
      final url = Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/'
        '${workerLatLng.longitude},${workerLatLng.latitude};'
        '${widget.gigLocation.longitude},${widget.gigLocation.latitude}'
        '?overview=full&geometries=polyline',
      );
      final res = await http.get(url);
      if (!mounted || _routeForWorkerId != worker.workerId) return;
      if (res.statusCode != 200) {
        if (attempt < 3) {
          await Future.delayed(const Duration(seconds: 5));
          if (mounted) _maybeFetchRoute(attempt: attempt + 1);
        }
        return;
      }
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final routes = body['routes'] as List<dynamic>?;
      if (routes == null || routes.isEmpty) return;
      final geometry =
          (routes[0] as Map<String, dynamic>)['geometry'] as String;
      final decoded = PolylinePoints()
          .decodePolyline(geometry)
          .map((p) => LatLng(p.latitude, p.longitude))
          .toList();
      if (!mounted || _routeForWorkerId != worker.workerId) return;
      setState(() {
        _routePoints = decoded;
        _routePointsOsm = decoded
            .map((p) => ll.LatLng(p.latitude, p.longitude))
            .toList();
      });
    } catch (_) {
      if (attempt < 3) {
        await Future.delayed(const Duration(seconds: 5));
        if (mounted) _maybeFetchRoute(attempt: attempt + 1);
      }
    }
  }

  List<LatLng> get _allPoints => [
    widget.gigLocation,
    for (final w in widget.workers)
      if (w.workerLocation != null)
        LatLng(w.workerLocation!.latitude, w.workerLocation!.longitude),
  ];

  void _fitBounds(List<LatLng> points) {
    if (points.isEmpty) return;
    if (points.length == 1) {
      if (_useGoogleMaps) {
        _googleMapController?.animateCamera(
          CameraUpdate.newLatLngZoom(points.first, 15.0),
        );
      } else if (_osmMapReady) {
        _osmController.move(
          ll.LatLng(points.first.latitude, points.first.longitude),
          15.0,
        );
      }
      return;
    }
    final swLat = points.map((p) => p.latitude).reduce(min);
    final swLng = points.map((p) => p.longitude).reduce(min);
    final neLat = points.map((p) => p.latitude).reduce(max);
    final neLng = points.map((p) => p.longitude).reduce(max);
    if (_useGoogleMaps) {
      _googleMapController?.animateCamera(
        CameraUpdate.newLatLngBounds(
          LatLngBounds(
            southwest: LatLng(swLat, swLng),
            northeast: LatLng(neLat, neLng),
          ),
          60,
        ),
      );
    } else if (_osmMapReady) {
      _osmController.fitCamera(
        fm.CameraFit.bounds(
          bounds: fm.LatLngBounds(
            ll.LatLng(swLat, swLng),
            ll.LatLng(neLat, neLng),
          ),
          padding: EdgeInsets.fromLTRB(60, 60, 60, 60 + widget.bottomPadding),
        ),
      );
    }
  }

  void _animateToAll() => _fitBounds(_allPoints);

  void _animateToSelection() {
    final worker = _selectedWorker;
    final geo = worker?.workerLocation;
    if (worker == null || geo == null) {
      _animateToAll();
      return;
    }
    _fitBounds([widget.gigLocation, LatLng(geo.latitude, geo.longitude)]);
  }

  Set<Marker> _buildGoogleMarkers() {
    return {
      Marker(
        markerId: const MarkerId('gig_location'),
        position: widget.gigLocation,
        icon: widget.dropoffLocation != null && _pickupIcon != null
            ? _pickupIcon!
            : BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueOrange),
        anchor: const Offset(0.5, 1),
        infoWindow: widget.dropoffLocation == null
            ? InfoWindow.noText
            : const InfoWindow(title: 'Pick-up'),
      ),
      if (widget.dropoffLocation != null)
        Marker(
          markerId: const MarkerId('dropoff_location'),
          position: widget.dropoffLocation!,
          icon: _dropoffIcon ??
              BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueGreen),
          anchor: const Offset(0.5, 1),
          infoWindow: const InfoWindow(title: 'Drop-off'),
        ),
      for (final w in widget.workers)
        if (w.workerLocation != null)
          Marker(
            markerId: MarkerId('worker_${w.workerId}'),
            position: LatLng(
              w.workerLocation!.latitude,
              w.workerLocation!.longitude,
            ),
            icon:
                _icons[w.workerId] ??
                BitmapDescriptor.defaultMarkerWithHue(
                  BitmapDescriptor.hueAzure,
                ),
            anchor: const Offset(0.5, 0.5),
            infoWindow: InfoWindow(title: w.workerName),
            onTap: () => widget.onWorkerTap(w.workerId),
          ),
    };
  }

  Widget _buildOsmMap() {
    final osmMarkers = <fm.Marker>[
      if (widget.dropoffLocation == null)
      fm.Marker(
        point: ll.LatLng(
          widget.gigLocation.latitude,
          widget.gigLocation.longitude,
        ),
        width: 32,
        height: 32,
        child: Container(
          decoration: BoxDecoration(
            color: Colors.orange,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2),
            boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)],
          ),
          child: const Icon(Icons.work_rounded, color: Colors.white, size: 16),
        ),
      ),
      if (widget.dropoffLocation != null) ...[
        _osmRoutePin(widget.gigLocation, RoutePin.pickup),
        _osmRoutePin(widget.dropoffLocation!, RoutePin.dropoff),
      ],
      for (final w in widget.workers)
        if (w.workerLocation != null)
          fm.Marker(
            point: ll.LatLng(
              w.workerLocation!.latitude,
              w.workerLocation!.longitude,
            ),
            width: 34,
            height: 34,
            child: GestureDetector(
              onTap: () => widget.onWorkerTap(w.workerId),
              child: _WorkerPinAvatar(
                photoUrl: _photoUrls[w.workerId],
                name: w.workerName,
                ringColor: w.workerId == widget.selectedWorkerId
                    ? kBlue
                    : Colors.white,
              ),
            ),
          ),
    ];
    return fm.FlutterMap(
      mapController: _osmController,
      options: fm.MapOptions(
        initialCenter: ll.LatLng(
          widget.gigLocation.latitude,
          widget.gigLocation.longitude,
        ),
        initialZoom: 14.0,
        interactionOptions: const fm.InteractionOptions(
          flags:
              fm.InteractiveFlag.pinchZoom |
              fm.InteractiveFlag.doubleTapZoom |
              fm.InteractiveFlag.drag |
              fm.InteractiveFlag.flingAnimation,
        ),
        onMapReady: () {
          if (mounted) setState(() => _osmMapReady = true);
          _animateToAll();
        },
      ),
      children: [
        fm.TileLayer(
          urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
          userAgentPackageName: 'com.giggre.mobile',
        ),
        if (_routePointsOsm.isNotEmpty)
          fm.PolylineLayer(
            polylines: [
              fm.Polyline(
                points: _routePointsOsm,
                color: kBlue,
                strokeWidth: 4,
              ),
            ],
          ),
        fm.MarkerLayer(markers: osmMarkers),
      ],
    );
  }

  @override
  void dispose() {
    _googleMapController?.dispose();
    _osmController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _useGoogleMaps
        ? GoogleMap(
            style: Theme.of(context).brightness == Brightness.dark
                ? kDarkMapStyle
                : null,
            onMapCreated: (controller) {
              _googleMapController = controller;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && !_didInitialFit) {
                  _didInitialFit = true;
                  _animateToAll();
                }
              });
            },
            initialCameraPosition: CameraPosition(
              target: widget.gigLocation,
              zoom: 14.0,
            ),
            myLocationEnabled: false,
            myLocationButtonEnabled: false,
            zoomControlsEnabled: false,
            padding: EdgeInsets.only(bottom: widget.bottomPadding),
            markers: _buildGoogleMarkers(),
            polylines: _routePoints.isNotEmpty
                ? {
                    Polyline(
                      polylineId: const PolylineId('route'),
                      points: _routePoints,
                      color: kBlue,
                      width: 4,
                    ),
                  }
                : {},
          )
        : _buildOsmMap();
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Cancel Reason Dialog — host states reason; admin decides approval
// ─────────────────────────────────────────────────────────────────────────────
class _CancelReasonDialog extends StatefulWidget {
  final TextEditingController controller;
  final bool immediate;
  const _CancelReasonDialog({required this.controller, this.immediate = false});

  @override
  State<_CancelReasonDialog> createState() => _CancelReasonDialogState();
}

class _CancelReasonDialogState extends State<_CancelReasonDialog> {
  bool _hasText = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
  }

  void _onChanged() {
    final has = widget.controller.text.trim().isNotEmpty;
    if (has != _hasText) setState(() => _hasText = has);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cardColor = Theme.of(context).cardColor;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return AlertDialog(
      backgroundColor: cardColor,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      contentPadding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.redAccent.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.cancel_outlined,
              color: Colors.redAccent,
              size: 28,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            widget.immediate ? 'Cancel Gig' : 'Request Cancellation',
            style: TextStyle(
              color: onSurface,
              fontSize: 17,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            widget.immediate
                ? 'No worker has been assigned yet, so this gig will be cancelled right away. Please tell us why.'
                : 'Your request will be reviewed by an admin before the gig is cancelled.',
            style: TextStyle(color: kSub, fontSize: 12),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: widget.controller,
            maxLines: 4,
            minLines: 3,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(color: onSurface, fontSize: 13),
            decoration: InputDecoration(
              hintText: 'Describe your reason for cancelling...',
              hintStyle: TextStyle(
                color: kSub.withValues(alpha: 0.6),
                fontSize: 13,
              ),
              filled: true,
              fillColor: isDark
                  ? Colors.white.withValues(alpha: 0.05)
                  : Colors.black.withValues(alpha: 0.04),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: Colors.redAccent.withValues(alpha: 0.3),
                ),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: Colors.redAccent.withValues(alpha: 0.25),
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(
                  color: Colors.redAccent,
                  width: 1.5,
                ),
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text('Go Back', style: TextStyle(color: kSub)),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: ElevatedButton(
                  onPressed: _hasText
                      ? () => Navigator.pop(context, true)
                      : null,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.redAccent,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: Colors.redAccent.withValues(
                      alpha: 0.35,
                    ),
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 13),
                  ),
                  child: const Text(
                    'Submit Request',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Swipeable vehicle shots (front / left / right / back) with the side name
/// and a page counter.
class _VehicleGallery extends StatefulWidget {
  final List<(String, String)> shots;
  const _VehicleGallery({required this.shots});

  @override
  State<_VehicleGallery> createState() => _VehicleGalleryState();
}

class _VehicleGalleryState extends State<_VehicleGallery> {
  int _page = 0;

  @override
  Widget build(BuildContext context) {
    final shots = widget.shots;
    return SizedBox(
      height: 260,
      child: Stack(
        children: [
          PageView.builder(
            itemCount: shots.length,
            onPageChanged: (i) => setState(() => _page = i),
            itemBuilder: (_, i) => CachedNetworkImage(
              imageUrl: shots[i].$2,
              fit: BoxFit.cover,
              width: double.infinity,
            ),
          ),
          Positioned(
            left: 10,
            top: 10,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                shots.length > 1
                    ? '${shots[_page].$1} · ${_page + 1}/${shots.length}'
                    : shots[_page].$1,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w600),
              ),
            ),
          ),
          if (shots.length > 1)
            Positioned(
              bottom: 10,
              left: 0,
              right: 0,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < shots.length; i++)
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      width: i == _page ? 16 : 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: Colors.white
                            .withValues(alpha: i == _page ? 0.95 : 0.55),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
