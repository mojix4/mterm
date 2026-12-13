// Failed-connect card shown over the terminal: what went wrong in plain words,
// what to check, the raw error under "Details", and Retry / Edit server.
import 'package:flutter/material.dart';

import '../connect_errors.dart';
import '../l10n.dart';
import '../privacy.dart';
import '../session.dart';
import '../themes.dart';

class ConnectErrorView extends StatefulWidget {
  const ConnectErrorView({super.key, required this.session, required this.onRetry, this.onEdit});
  final TermSession session;
  final VoidCallback onRetry;

  /// Opens the server form; null hides the button (Quick connect sessions).
  final VoidCallback? onEdit;

  @override
  State<ConnectErrorView> createState() => _ConnectErrorViewState();
}

class _ConnectErrorViewState extends State<ConnectErrorView> {
  bool details = false;

  IconData get _icon => switch (widget.session.failure) {
        NetFailure.dns => Icons.travel_explore,
        NetFailure.refused => Icons.block,
        NetFailure.timeout => Icons.timer_off_outlined,
        NetFailure.unreachable => Icons.wifi_off,
        null => Icons.error_outline,
      };

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    final l = S.of(context);
    final p = context.pal;
    final h = s.host;
    final addr = '${privacyOn ? maskHost(h.host) : h.host}:${h.port}';
    final hint = s.errorHint;
    final raw = s.errorDetails;
    return ColoredBox(
      color: p.bg.withValues(alpha: 0.72),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(14),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Container(
              key: const ValueKey('conn-error'),
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
              decoration: BoxDecoration(
                color: p.surface2,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: p.line),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Icon(_icon, color: p.red, size: 28),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(l['connFailed'], style: TextStyle(color: p.muted, fontSize: 12.5)),
                        const SizedBox(height: 2),
                        // the address stays left-to-right inside RTL text
                        Text('\u2066$addr\u2069',
                            style: TextStyle(color: p.text, fontSize: 14, fontWeight: FontWeight.w600)),
                      ]),
                    ),
                  ]),
                  const SizedBox(height: 12),
                  Text(s.errorIn(l) ?? l['connFailed'],
                      key: const ValueKey('conn-error-reason'),
                      style: TextStyle(color: p.text, fontSize: 15, fontWeight: FontWeight.w600)),
                  if (s.connectStage != null) ...[
                    const SizedBox(height: 4),
                    Text(l.f('connStoppedAt', {'stage': l[stageKey(s.connectStage!)]}),
                        key: const ValueKey('conn-error-stage'),
                        style: TextStyle(color: p.amber, fontSize: 13)),
                  ],
                  if (hint != null) ...[
                    const SizedBox(height: 6),
                    Text(l[hint], style: TextStyle(color: p.muted, fontSize: 13.5, height: 1.4)),
                  ],
                  if (raw != null && raw.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        key: const ValueKey('conn-details'),
                        style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 36)),
                        onPressed: () => setState(() => details = !details),
                        icon: Icon(details ? Icons.expand_less : Icons.expand_more, size: 18),
                        label: Text(l['errDetails']),
                      ),
                    ),
                    if (details)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(color: p.bg, borderRadius: BorderRadius.circular(10)),
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: SelectableText(uiText(raw),
                              style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: p.muted)),
                        ),
                      ),
                  ],
                  const SizedBox(height: 12),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      if (widget.onEdit != null)
                        OutlinedButton.icon(
                          key: const ValueKey('conn-edit'),
                          onPressed: widget.onEdit,
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          label: Text(l['editHost']),
                        ),
                      FilledButton.icon(
                        key: const ValueKey('conn-retry'),
                        onPressed: widget.onRetry,
                        icon: const Icon(Icons.refresh, size: 18),
                        label: Text(l['retry']),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shown while connecting: the stage it is at and a Cancel button, so a slow
/// or stuck connect is never just an endless spinner.
class ConnectingBanner extends StatelessWidget {
  const ConnectingBanner({super.key, required this.session, required this.onCancel});
  final TermSession session;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l = S.of(context);
    final p = context.pal;
    final st = session.connectStage;
    return Directionality(
      textDirection: l.direction,
      child: Container(
        key: const ValueKey('conn-progress'),
        padding: const EdgeInsetsDirectional.fromSTEB(14, 6, 6, 6),
        decoration: BoxDecoration(
          color: p.surface2,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: p.line),
        ),
        child: Row(children: [
          // static icon: an endless animation would also keep tests from settling
          Icon(Icons.hourglass_top, size: 18, color: p.amber),
          const SizedBox(width: 12),
          Expanded(
            child: Text('${l[stageKey(st ?? 'tcp')]}…',
                key: const ValueKey('conn-progress-stage'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.text, fontSize: 13.5)),
          ),
          TextButton(key: const ValueKey('conn-cancel'), onPressed: onCancel, child: Text(l['cancel'])),
        ]),
      ),
    );
  }
}
