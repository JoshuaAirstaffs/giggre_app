import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/services/invoice_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/currency_formatter.dart';
import 'active_gig_theme.dart';

// Work invoice screens (core/services/invoice_service.dart):
//  • showInvoiceSheet — the invoice for worker or host; the worker can add a
//    note while the host hasn't paid yet.
//  • reviewInvoiceBeforePaying — the host's "Review work proof" step before
//    the payment sheet: Approve & pay, or Dispute.

enum InvoiceDecision { approved, disputed, noInvoice }

String _fmtTime(DateTime? t) =>
    t == null ? '—' : DateFormat('MMM d, h:mm a').format(t.toLocal());

String _fmtHours(double h) {
  final mins = (h * 60).round();
  final hh = mins ~/ 60, mm = mins % 60;
  if (hh == 0) return '$mm min';
  return mm == 0 ? '$hh hr' : '$hh hr $mm min';
}

({String label, Color color}) _statusStyle(String status) => switch (status) {
  'approved' => (label: 'Approved', color: const Color(0xFF2E9D5B)),
  'disputed' => (label: 'Disputed', color: const Color(0xFFB3261E)),
  'paid' => (label: 'Paid', color: const Color(0xFF17263D)),
  'void' => (label: 'Void', color: const Color(0xFF6B7280)),
  _ => (label: 'Waiting for host', color: kBlue),
};

/// The invoice itself (no buttons).
class InvoiceDetails extends StatelessWidget {
  final WorkInvoice invoice;
  final bool isDark;
  const InvoiceDetails({super.key, required this.invoice, required this.isDark});

  @override
  Widget build(BuildContext context) {
    final inv = invoice;
    final primary = activeGigTextPrimary(isDark);
    final secondary = activeGigTextSecondary(isDark);
    final divider = activeGigDividerColor(isDark);
    final status = _statusStyle(inv.status);
    final money = CurrencyFormatter.format(inv.amount, inv.currencyCode);

    Widget row(String label, String value, {bool strong = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 118,
            child: Text(label, style: TextStyle(color: secondary, fontSize: 12.5)),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                color: primary,
                fontSize: strong ? 15 : 13,
                fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );

    Widget section(String title) => Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 4),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(color: secondary, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.6),
      ),
    );

    final payLines = <Widget>[
      if (inv.isHourly) ...[
        row('Rate', '${CurrencyFormatter.format(inv.hourlyRate ?? 0, inv.currencyCode)} / hr'),
        if (inv.hoursWorked != null) row('Time worked', _fmtHours(inv.hoursWorked!)),
        if (inv.estimateHours != null) row('Host estimate', _fmtHours(inv.estimateHours!)),
        if (inv.hoursBilled != null)
          row('Billed', '${_fmtHours(inv.hoursBilled!)}${inv.capped ? ' (capped at 1.5× estimate)' : ''}'),
      ] else
        row('Pay', 'Flat rate'),
      row('Amount', money, strong: true),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Work Invoice', style: TextStyle(color: primary, fontSize: 18, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 2),
                  Text(inv.number, style: TextStyle(color: secondary, fontSize: 12.5)),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: status.color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                status.label,
                style: TextStyle(color: status.color, fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        Divider(height: 22, color: divider),
        section('Gig'),
        row('Title', inv.gigTitle),
        if (inv.gsins != null && inv.gsins!.isNotEmpty) row('Task code', inv.gsins!),
        if (inv.area.isNotEmpty) row('Area', inv.area),
        row('Worker', inv.workerName),
        row('Host', inv.hostName.isEmpty ? '—' : inv.hostName),
        section('Work record (from the app)'),
        row('Accepted', _fmtTime(inv.acceptedAt)),
        row('Arrived', _fmtTime(inv.arrivedAt)),
        row('Started', _fmtTime(inv.workStartedAt)),
        row('Completed', _fmtTime(inv.workCompletedAt)),
        if (inv.hasDeliveryPhotos) row('Proof', 'Pick-up / drop-off photos on the gig'),
        section('Pay'),
        ...payLines,
        if (inv.workerNote.isNotEmpty) ...[
          section('Worker note'),
          Text(inv.workerNote, style: TextStyle(color: primary, fontSize: 13, height: 1.4)),
        ],
        if (inv.status == 'disputed' && inv.disputeReason.isNotEmpty) ...[
          section('Dispute'),
          Text(inv.disputeReason, style: const TextStyle(color: Color(0xFFB3261E), fontSize: 13, height: 1.4)),
        ],
        if (inv.isPaid) ...[
          section('Payment'),
          row('Paid', CurrencyFormatter.format(inv.paidAmount ?? inv.amount, inv.currencyCode), strong: true),
          if (inv.paymentMethod != null) row('Method', _methodLabel(inv.paymentMethod!, inv.paidBy)),
          if (inv.adjustmentReason != null && inv.adjustmentReason!.isNotEmpty)
            row('Adjusted', inv.adjustmentReason!),
          row('Paid on', _fmtTime(inv.paidAt)),
        ],
        const SizedBox(height: 14),
        Text(
          'Amounts and times come from the gig in the Giggre app. Not an official tax receipt.',
          style: TextStyle(color: secondary, fontSize: 11, height: 1.4),
        ),
      ],
    );
  }

  static String _methodLabel(String method, String? paidBy) {
    final base = switch (method) {
      'cash' => 'Cash',
      'gcash' => 'GCash',
      'wallet' => 'Gig Wallet',
      'outside' => 'Paid outside Giggre',
      _ => method[0].toUpperCase() + method.substring(1),
    };
    return paidBy == 'receiver' ? '$base (paid by the receiver)' : base;
  }
}

/// The invoice in a bottom sheet. Waits for the backend to create it, so the
/// worker can open it right after Gig Complete.
Future<void> showInvoiceSheet(
  BuildContext context, {
  required String invoiceId,
  required bool viewerIsWorker,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _InvoiceSheet(invoiceId: invoiceId, viewerIsWorker: viewerIsWorker),
  );
}

class _InvoiceSheet extends StatefulWidget {
  final String invoiceId;
  final bool viewerIsWorker;
  const _InvoiceSheet({required this.invoiceId, required this.viewerIsWorker});

  @override
  State<_InvoiceSheet> createState() => _InvoiceSheetState();
}

class _InvoiceSheetState extends State<_InvoiceSheet> {
  late final Stream<WorkInvoice?> _stream = InvoiceService.watch(widget.invoiceId);
  final _noteCtrl = TextEditingController();
  bool _noteLoaded = false;
  bool _saving = false;

  @override
  void dispose() {
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveNote() async {
    setState(() => _saving = true);
    try {
      await InvoiceService.setWorkerNote(widget.invoiceId, _noteCtrl.text);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Note saved to your invoice.'), behavior: SnackBarBehavior.floating),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't save the note. Try again."), behavior: SnackBarBehavior.floating),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return _SheetFrame(
      isDark: isDark,
      child: StreamBuilder<WorkInvoice?>(
        stream: _stream,
        builder: (context, snap) {
          final inv = snap.data;
          if (inv == null && snap.hasError) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 8),
              child: Column(
                children: [
                  Icon(Icons.receipt_long_rounded, color: activeGigTextSecondary(isDark), size: 32),
                  const SizedBox(height: 12),
                  Text(
                    "Your invoice is taking longer than usual. You'll find it in "
                    "Gig history once it's ready.",
                    textAlign: TextAlign.center,
                    style: TextStyle(color: activeGigTextSecondary(isDark), fontSize: 13),
                  ),
                  const SizedBox(height: 16),
                  TextButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: const Text('Close'),
                  ),
                ],
              ),
            );
          }
          if (inv == null) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 36),
              child: Column(
                children: [
                  const CircularProgressIndicator(strokeWidth: 2.5),
                  const SizedBox(height: 14),
                  Text(
                    'Preparing your invoice…',
                    style: TextStyle(color: activeGigTextSecondary(isDark), fontSize: 13),
                  ),
                ],
              ),
            );
          }
          final canNote = widget.viewerIsWorker && (inv.status == 'submitted' || inv.status == 'disputed');
          if (canNote && !_noteLoaded) {
            _noteCtrl.text = inv.workerNote;
            _noteLoaded = true;
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InvoiceDetails(invoice: inv, isDark: isDark),
              if (canNote) ...[
                const SizedBox(height: 16),
                TextField(
                  controller: _noteCtrl,
                  maxLength: 500,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: 'Note for the host (optional)',
                    hintText: 'e.g. Also fixed the leaking faucet in the kitchen',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                FilledButton(
                  onPressed: _saving ? null : _saveNote,
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                  child: Text(_saving ? 'Saving…' : 'Save note'),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// Host step before the payment sheet. Returns [InvoiceDecision.noInvoice]
/// straight away when the gig has no invoice (older gigs), so paying works
/// exactly as before; null when the host closes the sheet.
Future<InvoiceDecision?> reviewInvoiceBeforePaying(
  BuildContext context, {
  required String invoiceId,
}) async {
  final inv = await InvoiceService.fetch(invoiceId);
  if (inv == null || inv.isPaid || inv.status == 'void') return InvoiceDecision.noInvoice;
  if (!context.mounted) return null;
  return showModalBottomSheet<InvoiceDecision>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _HostReviewSheet(invoiceId: invoiceId),
  );
}

class _HostReviewSheet extends StatefulWidget {
  final String invoiceId;
  const _HostReviewSheet({required this.invoiceId});

  @override
  State<_HostReviewSheet> createState() => _HostReviewSheetState();
}

class _HostReviewSheetState extends State<_HostReviewSheet> {
  late final Stream<WorkInvoice?> _stream = InvoiceService.watch(widget.invoiceId);
  bool _busy = false;

  Future<void> _approve() async {
    setState(() => _busy = true);
    try {
      await InvoiceService.approve(widget.invoiceId);
      if (mounted) Navigator.pop(context, InvoiceDecision.approved);
    } catch (_) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't save your approval. Try again."), behavior: SnackBarBehavior.floating),
        );
      }
    }
  }

  Future<void> _dispute() async {
    final reason = await showDialog<String>(context: context, builder: (_) => const _DisputeDialog());
    if (reason == null || reason.trim().isEmpty || !mounted) return;
    setState(() => _busy = true);
    try {
      await InvoiceService.dispute(widget.invoiceId, reason);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Dispute sent. Message the worker to sort it out — you can still pay once you agree.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      Navigator.pop(context, InvoiceDecision.disputed);
    } catch (_) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't send the dispute. Try again."), behavior: SnackBarBehavior.floating),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return _SheetFrame(
      isDark: isDark,
      child: StreamBuilder<WorkInvoice?>(
        stream: _stream,
        builder: (context, snap) {
          final inv = snap.data;
          if (inv == null && snap.hasError) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 8),
              child: Column(
                children: [
                  Icon(Icons.receipt_long_rounded, color: activeGigTextSecondary(isDark), size: 32),
                  const SizedBox(height: 12),
                  Text(
                    "Your invoice is taking longer than usual. You'll find it in "
                    "Gig history once it's ready.",
                    textAlign: TextAlign.center,
                    style: TextStyle(color: activeGigTextSecondary(isDark), fontSize: 13),
                  ),
                  const SizedBox(height: 16),
                  TextButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: const Text('Close'),
                  ),
                ],
              ),
            );
          }
          if (inv == null) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: 36),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2.5)),
            );
          }
          final disputed = inv.status == 'disputed';
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Review work proof',
                style: TextStyle(color: activeGigTextPrimary(isDark), fontSize: 13, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 10),
              InvoiceDetails(invoice: inv, isDark: isDark),
              const SizedBox(height: 16),
              Row(
                children: [
                  if (!disputed) ...[
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _busy ? null : _dispute,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(48),
                          foregroundColor: const Color(0xFFB3261E),
                          side: const BorderSide(color: Color(0xFFB3261E)),
                        ),
                        child: const Text('Dispute', style: TextStyle(fontWeight: FontWeight.w700)),
                      ),
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                      onPressed: _busy ? null : _approve,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        backgroundColor: kGold,
                        foregroundColor: const Color(0xFF2A1A00),
                      ),
                      child: Text(
                        disputed ? 'Resolved — approve & pay' : 'Approve & pay',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class _DisputeDialog extends StatefulWidget {
  const _DisputeDialog();
  @override
  State<_DisputeDialog> createState() => _DisputeDialogState();
}

class _DisputeDialogState extends State<_DisputeDialog> {
  final _ctrl = TextEditingController();
  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('What doesn\'t match?'),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        maxLength: 1000,
        minLines: 3,
        maxLines: 6,
        decoration: const InputDecoration(
          hintText: 'e.g. The worker left at 2 PM, not 4 PM',
          border: OutlineInputBorder(),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.pop(context, _ctrl.text),
          child: const Text('Send dispute'),
        ),
      ],
    );
  }
}

class _SheetFrame extends StatelessWidget {
  final bool isDark;
  final Widget child;
  const _SheetFrame({required this.isDark, required this.child});

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.viewInsetsOf(context).bottom + MediaQuery.paddingOf(context).bottom;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.9),
      child: Container(
        decoration: BoxDecoration(
          color: activeGigCardBg(isDark),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(20, 12, 20, 20 + bottom),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(color: kBorder, borderRadius: BorderRadius.circular(2)),
                ),
              ),
              child,
            ],
          ),
        ),
      ),
    );
  }
}
