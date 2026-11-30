import 'package:flutter/material.dart';

import 'confirm_modal.dart';

// Confirmation modals for the end of a receiver-pays delivery — same shape as
// the app's other single-message modals (application_sent_modal.dart):
// icon badge, title, the amount up front, a short explanation, then a
// full-width confirm button over a quiet "Not yet".
//
//   showCashReceivedModal     worker: "Did Juan pay you ₱150?"
//   showConfirmDeliveryModal  host:   "Confirm the delivery?"

const _green = Color(0xFF22C55E);

Future<bool> showCashReceivedModal(
  BuildContext context, {
  required String payerName,
  required String amountText,
}) {
  return showConfirmModal(
    context,
    icon: Icons.payments_rounded,
    color: _green,
    title: 'Cash received?',
    highlightText: amountText,
    highlightCaption: 'from $payerName',
    message: 'Only confirm once you have the cash in hand. This completes the gig and adds it to your earnings.',
    confirmLabel: "Yes, I've been paid",
  );
}

Future<bool> showConfirmDeliveryModal(
  BuildContext context, {
  required String payerName,
  required String workerName,
  required String amountText,
}) {
  return showConfirmModal(
    context,
    icon: Icons.inventory_2_rounded,
    color: const Color(0xFFD88810),
    title: 'Confirm the delivery?',
    highlightText: amountText,
    highlightCaption: '$payerName pays $workerName in cash',
    message: "Check the drop-off photo first. After you confirm, $workerName collects the cash and marks it as received. No payment code needed.",
    confirmLabel: 'Confirm delivery',
  );
}
