import 'package:flutter/material.dart';

import '../../core/services/gig_location_privacy.dart';
import '../../core/theme/app_colors.dart';
import 'active_gig_theme.dart';

// Exact-location requests (core/services/gig_location_privacy.dart).
//
// Worker side: until the host approves, the gig shows only its area and a
// ~1 km pin. WorkerExactLocationCard lets the worker ask, then shows the
// request's status. Host side: HostLocationRequestsCard lists pending asks
// on a gig with Approve / Deny.

class WorkerExactLocationCard extends StatefulWidget {
  final String collection;
  final String gigId;
  final String hostId;
  final String gigTitle;
  final String workerName;
  final String workerId;
  final bool isDark;

  const WorkerExactLocationCard({
    super.key,
    required this.collection,
    required this.gigId,
    required this.hostId,
    required this.gigTitle,
    required this.workerName,
    required this.workerId,
    required this.isDark,
  });

  @override
  State<WorkerExactLocationCard> createState() =>
      _WorkerExactLocationCardState();
}

class _WorkerExactLocationCardState extends State<WorkerExactLocationCard> {
  late final Stream<String?> _status = GigLocationPrivacy.requestStatus(
    widget.collection,
    widget.gigId,
    widget.workerId,
  );
  bool _sending = false;

  Future<void> _ask() async {
    setState(() => _sending = true);
    try {
      await GigLocationPrivacy.request(
        collection: widget.collection,
        gigId: widget.gigId,
        workerName: widget.workerName,
        hostId: widget.hostId,
        gigTitle: widget.gigTitle,
      );
    } catch (e) {
      debugPrint('[LocationRequest] request failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text("Couldn't send the request. Check your connection and try again."),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isDark;
    return StreamBuilder<String?>(
      stream: _status,
      builder: (context, snap) {
        final status = snap.data;
        // Approved: the exact location is showing, nothing to ask for.
        if (status == 'approved') return const SizedBox.shrink();
        final (icon, title, body) = switch (status) {
          'pending' => (
            Icons.hourglass_top_rounded,
            'Waiting for the host',
            'You asked for the exact location. You\'ll get a notification when the host answers.',
          ),
          'denied' => (
            Icons.location_off_rounded,
            'The host kept the location private',
            'Message the host in chat to arrange where to meet, or ask again.',
          ),
          _ => (
            Icons.near_me_disabled_rounded,
            'Showing the area only',
            'The pin is within about 1 km. Ask the host to share the exact location.',
          ),
        };
        final canAsk = status == null || status == 'denied';
        return Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: activeGigCardBg(isDark),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: activeGigCardBorder(isDark)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, size: 20, color: kWorkerAccent.solid),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            color: activeGigTextPrimary(isDark),
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          body,
                          style: TextStyle(
                            color: activeGigTextSecondary(isDark),
                            fontSize: 12,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (canAsk) ...[
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  height: 40,
                  child: FilledButton.icon(
                    onPressed: _sending ? null : _ask,
                    style: FilledButton.styleFrom(
                      backgroundColor: kWorkerAccent.solid,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    icon: _sending
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.my_location_rounded, size: 18),
                    label: Text(
                      status == 'denied'
                          ? 'Ask again'
                          : 'Request exact location',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class HostLocationRequestsCard extends StatefulWidget {
  final String collection;
  final String gigId;
  final bool isDark;
  final EdgeInsetsGeometry padding;

  const HostLocationRequestsCard({
    super.key,
    required this.collection,
    required this.gigId,
    required this.isDark,
    this.padding = const EdgeInsets.only(bottom: 14),
  });

  @override
  State<HostLocationRequestsCard> createState() =>
      _HostLocationRequestsCardState();
}

class _HostLocationRequestsCardState extends State<HostLocationRequestsCard> {
  late final Stream<List<Map<String, dynamic>>> _pending =
      GigLocationPrivacy.pendingRequests(widget.collection, widget.gigId);
  final Set<String> _busy = {};

  Future<void> _decide(String workerId, bool approve) async {
    setState(() => _busy.add(workerId));
    try {
      await GigLocationPrivacy.decide(
        collection: widget.collection,
        gigId: widget.gigId,
        workerId: workerId,
        approve: approve,
      );
    } catch (e) {
      debugPrint('[LocationRequest] decide failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text("Couldn't save your answer. Check your connection and try again."),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy.remove(workerId));
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isDark;
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: _pending,
      builder: (context, snap) {
        final requests = snap.data ?? const [];
        if (requests.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: widget.padding,
          child: Column(
            children: [
              for (final r in requests)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                  decoration: BoxDecoration(
                    color: activeGigCardBg(isDark),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: kHostAccent.solid.withValues(alpha: 0.5)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.share_location_rounded, size: 20, color: kHostAccent.solid),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              '${(r['workerName'] as String?)?.trim().isNotEmpty == true ? r['workerName'] : 'Your worker'} asked for the exact location',
                              style: TextStyle(
                                color: activeGigTextPrimary(isDark),
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Padding(
                        padding: const EdgeInsets.only(left: 30),
                        child: Text(
                          'Approving shows them the exact pin and full address. Until then they only see the area.',
                          style: TextStyle(
                            color: activeGigTextSecondary(isDark),
                            fontSize: 12,
                            height: 1.35,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: _busy.contains(r['workerId'])
                                  ? null
                                  : () => _decide(r['workerId'] as String, false),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: activeGigTextPrimary(isDark),
                                side: BorderSide(color: activeGigCardBorder(isDark)),
                                minimumSize: const Size.fromHeight(40),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              child: const Text('Deny', style: TextStyle(fontWeight: FontWeight.w700)),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton(
                              onPressed: _busy.contains(r['workerId'])
                                  ? null
                                  : () => _decide(r['workerId'] as String, true),
                              style: FilledButton.styleFrom(
                                backgroundColor: kGold,
                                foregroundColor: const Color(0xFF2A1A00),
                                minimumSize: const Size.fromHeight(40),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              child: const Text('Approve', style: TextStyle(fontWeight: FontWeight.w800)),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
