import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';

// ── Who pays on a delivery gig ──────────────────────────────────────────────
//
// Payment is cash in person: the host shows a 6-digit code and the worker
// enters it to confirm they were paid. On a delivery the worker ends at the
// drop-off, so the host picks who meets them there with the cash:
//
//   deliveryPayer  'host'      the host is at the drop-off and pays
//                  'receiver'  someone else receives the item and pays; no
//                              code — the host confirms the delivery and the
//                              worker taps "Cash received" (working_ui.dart)
//   receiverName   who receives the item (receiver pays only)
//   receiverPhone  optional, so the worker can call them at the drop-off
//
// Only on gigs with a drop-off (core/utils/gig_route.dart).

const kDeliveryPayerField = 'deliveryPayer';
const kReceiverNameField = 'receiverName';
const kReceiverPhoneField = 'receiverPhone';

enum DeliveryPayer { host, receiver }

class DeliveryPayment {
  final DeliveryPayer payer;
  final String receiverName;
  final String receiverPhone;

  const DeliveryPayment(this.payer, [this.receiverName = '', this.receiverPhone = '']);

  bool get receiverPays => payer == DeliveryPayer.receiver;

  /// Who hands the worker the cash, for copy: "the host" / "Juan".
  String get payerLabel => receiverPays
      ? (receiverName.isNotEmpty ? receiverName : 'the receiver')
      : 'the host';

  /// From a gig doc; host pays when nothing was set (older delivery gigs).
  static DeliveryPayment fromData(Map<String, dynamic>? d) {
    final receiver = d?[kDeliveryPayerField] == 'receiver';
    return DeliveryPayment(
      receiver ? DeliveryPayer.receiver : DeliveryPayer.host,
      receiver ? ((d?[kReceiverNameField] as String?) ?? '').trim() : '',
      receiver ? ((d?[kReceiverPhoneField] as String?) ?? '').trim() : '',
    );
  }
}

/// Fields to write for a gig. Route gigs get the payer (and the receiver's
/// details when they pay); other gigs get nothing on create and have them
/// removed on edit.
Map<String, dynamic> deliveryPaymentFields({
  required bool isRouteGig,
  required bool isEdit,
  required DeliveryPayer payer,
  required String receiverName,
  required String receiverPhone,
}) {
  final del = FieldValue.delete();
  if (!isRouteGig) {
    return isEdit
        ? {kDeliveryPayerField: del, kReceiverNameField: del, kReceiverPhoneField: del}
        : const {};
  }
  if (payer == DeliveryPayer.host) {
    return {
      kDeliveryPayerField: 'host',
      if (isEdit) kReceiverNameField: del,
      if (isEdit) kReceiverPhoneField: del,
    };
  }
  final phone = receiverPhone.trim();
  return {
    kDeliveryPayerField: 'receiver',
    kReceiverNameField: receiverName.trim(),
    if (phone.isNotEmpty) kReceiverPhoneField: phone,
    if (phone.isEmpty && isEdit) kReceiverPhoneField: del,
  };
}

/// "Who pays the worker?" on the post-gig forms, under the drop-off point.
class DeliveryPayerField extends StatelessWidget {
  const DeliveryPayerField({
    super.key,
    required this.payer,
    required this.onChanged,
    required this.nameController,
    required this.phoneController,
    this.showNameError = false,
    this.accent = kBlue,
  });

  final DeliveryPayer payer;
  final ValueChanged<DeliveryPayer> onChanged;
  final TextEditingController nameController;
  final TextEditingController phoneController;
  final bool showNameError;

  /// The posting screen's colour, so the choice matches the rest of the form.
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;

    Widget option(DeliveryPayer value, IconData icon, String title, String body) {
      final active = payer == value;
      return Semantics(
        selected: active,
        button: true,
        child: InkWell(
          onTap: () => onChanged(value),
          borderRadius: BorderRadius.circular(12),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: active ? accent.withValues(alpha: 0.08) : Theme.of(context).cardColor,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: active ? accent.withValues(alpha: 0.6) : Theme.of(context).dividerColor,
                width: active ? 1.5 : 1,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 20, color: active ? accent : kSub),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                          color: onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(body, style: TextStyle(fontSize: 11.5, color: kSub, height: 1.3)),
                    ],
                  ),
                ),
                Icon(
                  active ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                  size: 20,
                  color: active ? accent : kSub,
                ),
              ],
            ),
          ),
        ),
      );
    }

    InputDecoration deco(String label, {String? error}) => InputDecoration(
      labelText: label,
      errorText: error,
      isDense: true,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        option(
          DeliveryPayer.host,
          Icons.person_pin_circle_outlined,
          'I pay on delivery',
          "You're at the drop-off and pay the worker cash when it arrives.",
        ),
        const SizedBox(height: 8),
        option(
          DeliveryPayer.receiver,
          Icons.people_outline_rounded,
          'Receiver pays on delivery',
          'Someone else receives it and pays the worker cash.',
        ),
        if (payer == DeliveryPayer.receiver) ...[
          const SizedBox(height: 12),
          TextField(
            controller: nameController,
            textCapitalization: TextCapitalization.words,
            decoration: deco(
              "Receiver's name *",
              error: showNameError && nameController.text.trim().isEmpty
                  ? "Add the receiver's name"
                  : null,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: phoneController,
            keyboardType: TextInputType.phone,
            decoration: deco("Receiver's phone (optional)"),
          ),
          const SizedBox(height: 6),
          Text(
            'The worker sees these after being accepted, to find the receiver at the drop-off.',
            style: TextStyle(fontSize: 11, color: kSub),
          ),
        ],
      ],
    );
  }
}
