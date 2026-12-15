import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:qr_code_scanner_plus/qr_code_scanner_plus.dart';

import '../../blocs/contacts/contacts_bloc.dart';
import '../../blocs/contacts/contacts_event.dart';
import '../../services/linked_agent_service.dart';
import '../../services/location_manager.dart';
import '../../services/room_service.dart';
import '../../services/sharing_state_notifier.dart';
import '../../styles/grid_colors.dart';
import '../../styles/tokens.dart';
import '../../utilities/message_parser.dart';
import '../../utilities/time_ago_formatter.dart';
import '../../widgets/grid/grid_button.dart';
import '../../widgets/grid/grid_mono.dart';
import '../../widgets/grid/grid_sheet.dart';
import '../../widgets/grid/grid_status_pill.dart';

class LinkedAgentsScreen extends StatefulWidget {
  const LinkedAgentsScreen({super.key, this.pairingId});
  final String? pairingId;

  @override
  State<LinkedAgentsScreen> createState() => _LinkedAgentsScreenState();
}

class _LinkedAgentsScreenState extends State<LinkedAgentsScreen> {
  late final RoomService _rooms;
  late final LinkedAgentService _service;
  List<LinkedAgent> _agents = [];
  Set<String> _blocked = {}, _removing = {};
  final Map<String, Map<String, dynamic>?> _lastSent = {};
  final Map<String, List<Map<String, dynamic>>> _history = {};
  final Set<String> _expandedHistory = {};
  final Map<String, ScrollController> _historyControllers = {};
  final Map<String, Timer> _retryDelays = {};
  final Map<String, int> _attempts = {};
  bool _sending = false;
  bool _gettingLocation = false;
  Timer? _timer;
  bool _busy = false, _loading = true, _refreshing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _rooms = context.read<RoomService>();
    _service = _rooms.linkedAgents;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _load();
      if (mounted && widget.pairingId != null) await _pair(widget.pairingId!);
    });
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_busy) unawaited(_load());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final timer in _retryDelays.values) {
      timer.cancel();
    }
    for (final controller in _historyControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      try {
        _agents = await _service.refresh();
        _error = null;
      } catch (e) {
        _agents = await _service.cached();
        _error = 'Could not refresh agents. Showing saved connections.';
      }
      _blocked = await _service.locallyBlocked();
      _removing = await _service.pendingRemovals();
      for (final agent in _agents) {
        try {
          _lastSent[agent.id] = await _service.lastSent(agent.id);
          _history[agent.id] = await _service.sentHistory(agent.id);
        } catch (_) {
          _lastSent[agent.id] = null;
          _history[agent.id] = [];
        }
      }
      if (mounted &&
          !_busy &&
          _error == null &&
          !context.read<SharingStateNotifier>().isPaused) {
        final waiting = _agents
            .where((a) =>
                a.state == 'active' &&
                a.sharing &&
                a.roomId != null &&
                !_blocked.contains(a.id) &&
                !_removing.contains(a.id) &&
                _lastSent[a.id] == null &&
                (_attempts[a.id] ?? 0) < 3 &&
                _retryDelays[a.id]?.isActive != true)
            .toList();
        if (waiting.isNotEmpty) {
          for (final agent in waiting) {
            _retryDelays[agent.id] = Timer(const Duration(seconds: 30), () {});
            _attempts[agent.id] = (_attempts[agent.id] ?? 0) + 1;
          }
          await _sendLocations(waiting);
        }
      }
    } finally {
      _refreshing = false;
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _sendLocations(List<LinkedAgent> agents,
      {bool manual = false}) async {
    if (_sending || !mounted || context.read<SharingStateNotifier>().isPaused) {
      return;
    }
    setState(() {
      _sending = true;
      _gettingLocation = true;
    });
    try {
      final location =
          await context.read<LocationManager>().grabLocationAndPing();
      if (!mounted) return;
      setState(() => _gettingLocation = false);
      var sent = location != null;
      for (final agent in agents) {
        if (location == null || agent.roomId == null) continue;
        final confirmed =
            await _rooms.sendLocationEvent(agent.roomId!, location);
        sent = sent && confirmed;
        _lastSent[agent.id] = await _service.lastSent(agent.id);
        _history[agent.id] = await _service.sentHistory(agent.id);
      }
      if (manual && !sent) {
        _error =
            'No update sent yet. Check location permission and sharing, then retry.';
      }
    } catch (_) {
      if (manual) _error = 'Could not send a location yet. Please retry.';
    } finally {
      if (mounted) {
        setState(() {
          _sending = false;
          _gettingLocation = false;
        });
      }
    }
  }

  Future<void> _action(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    String? failure;
    try {
      await action();
    } catch (e) {
      failure = e.toString().replaceFirst('Bad state: ', '');
    } finally {
      if (mounted) {
        await _load();
        if (mounted) {
          setState(() {
            _busy = false;
            _error = failure ?? _error;
          });
        }
      }
    }
  }

  Future<void> _scan() async {
    final id = await Navigator.push<String>(context,
        MaterialPageRoute(builder: (_) => const AgentPairingScanner()));
    if (id != null && mounted) await _pair(id);
  }

  Future<void> _pair(String id) => _action(() async {
        final pending = await _service.preview(id);
        if (!mounted) return;
        final approved = await _confirm(
          title: 'Connect ${pending.name}?',
          confirmLabel: 'Allow location access',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                  'Check that this code matches the one displayed by your agent.'),
              const SizedBox(height: 16),
              Center(
                  child: GridMono(pending.confirmationCode,
                      size: 28, color: context.gridColors.mint)),
              const SizedBox(height: 16),
              const Text(
                  'Allow this agent to read your precise location, accuracy, and timestamps '
                  'while sharing is enabled, including in the background when your phone permits it. '
                  'This lets the agent provide location-aware assistance. '
                  'Your AI provider may receive and retain locations when the agent uses them. '
                  'Any agent allowed to use this Grid connection can access your shared locations. '
                  'You can pause or remove access here. Locations already received cannot be recalled.'),
            ],
          ),
        );
        if (approved != true) return;
        final agent = await _service.approve(id);
        final roomId = await _rooms.createAgentRoom(agent);
        await _service.bindRoom(id, roomId);
        if (mounted) context.read<ContactsBloc>().add(RefreshContacts());
      });

  Future<void> _remove(LinkedAgent agent) async {
    final confirmed = await _confirm(
      title: 'Remove ${agent.name}?',
      confirmLabel: 'Remove agent',
      destructive: true,
      content: const Text(
          'This stops future location access. Locations the agent already received cannot be recalled.'),
    );
    if (confirmed != true || !mounted) return;
    await _action(() async {
      await _service.remove(agent.id);
      if (agent.roomId != null) await _rooms.leaveRoom(agent.roomId!);
      if (mounted) context.read<ContactsBloc>().add(RefreshContacts());
    });
  }

  Future<bool?> _confirm(
          {required String title,
          required String confirmLabel,
          required Widget content,
          bool destructive = false}) =>
      showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => GridSheetContainer(
          child: ConstrainedBox(
            constraints:
                BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.9),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              GridSheetHeader(title: title),
              Flexible(
                  child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                child: DefaultTextStyle(
                    style: GoogleFonts.getFont('Geist',
                        fontSize: 14, height: 1.5, color: ctx.gridColors.text2),
                    child: content),
              )),
              Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    GridButton(
                        label: confirmLabel,
                        style: destructive
                            ? GridButtonStyle.danger
                            : GridButtonStyle.primary,
                        onPressed: () => Navigator.pop(ctx, true)),
                    const SizedBox(height: 8),
                    GridButton(
                        label: 'Cancel',
                        style: GridButtonStyle.ghost,
                        onPressed: () => Navigator.pop(ctx, false)),
                  ])),
            ]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final globallyPaused = context.watch<SharingStateNotifier>().isPaused;
    final c = context.gridColors;
    return Scaffold(
      backgroundColor: c.bg,
      appBar: _agentAppBar(context, 'Linked agents', actions: [
        Padding(
          padding: const EdgeInsets.only(right: 18),
          child: Tooltip(
            message: 'Refresh agents',
            child: GridNavIconButton(
              icon: Icons.refresh_rounded,
              onPressed: _busy || _refreshing ? null : _load,
            ),
          ),
        ),
      ]),
      body: SafeArea(
          top: false,
          child: RefreshIndicator.adaptive(
            onRefresh: _load,
            color: c.mint,
            backgroundColor: c.surface,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 32),
              children: [
                Text(
                    'Give your personal agent access to your location. You approve each connection here.',
                    style: GoogleFonts.getFont('Geist',
                        fontSize: 14, height: 1.5, color: c.text2)),
                const SizedBox(height: 18),
                GridButton(
                    label: 'Connect an agent',
                    icon: Icons.qr_code_scanner_rounded,
                    onPressed: _busy || _sending ? null : _scan),
                if (_busy || _loading || _sending)
                  Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Center(
                          child: SizedBox.square(
                              dimension: 20,
                              child: CircularProgressIndicator.adaptive(
                                  strokeWidth: 2,
                                  valueColor:
                                      AlwaysStoppedAnimation(c.mint))))),
                if (_error != null)
                  Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text(_error!,
                          style:
                              GoogleFonts.getFont('Geist', color: c.danger))),
                if (!_loading && _agents.isEmpty)
                  Padding(
                      padding: const EdgeInsets.symmetric(vertical: 32),
                      child: Text(
                          'No linked agents yet. Set up the Grid MCP connector or OpenClaw plugin, then scan its pairing code.',
                          style: GoogleFonts.getFont('Geist',
                              fontSize: 14, height: 1.5, color: c.text2))),
                for (final agent in _agents) _card(agent, globallyPaused),
              ],
            ),
          )),
    );
  }

  Widget _card(LinkedAgent agent, bool globallyPaused) {
    final c = context.gridColors;
    final removing = _removing.contains(agent.id) || agent.state == 'revoking';
    final paused = _blocked.contains(agent.id) || !agent.sharing;
    final snapshot = _lastSent[agent.id];
    final status = removing
        ? 'Removal pending'
        : agent.state != 'active'
            ? 'Waiting for agent'
            : globallyPaused
                ? 'Grid sharing paused'
                : paused
                    ? 'Paused'
                    : snapshot == null
                        ? 'Waiting for location'
                        : 'Sharing';
    final canSend = agent.state == 'active' &&
        agent.roomId != null &&
        !paused &&
        !removing &&
        !globallyPaused;
    return Container(
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(GridTokens.rLg),
          border: Border.all(color: c.hairline)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                  color: c.mintSoft, borderRadius: BorderRadius.circular(12)),
              child: Icon(Icons.smart_toy_outlined, color: c.mint, size: 22)),
          const SizedBox(width: 12),
          Expanded(
              child: Text(agent.name,
                  style: GoogleFonts.getFont('Geist',
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: c.text))),
          GridMono('AGENT', color: c.text3, size: 10),
        ]),
        const SizedBox(height: 14),
        GridStatusPill(
            label: status,
            kind: canSend && snapshot != null
                ? GridStatusKind.live
                : GridStatusKind.paused,
            icon: canSend && snapshot == null ? Icons.schedule_rounded : null),
        const SizedBox(height: 8),
        GridMono(
            'Linked ${agent.createdAt.toLocal().toString().split(' ').first}',
            color: c.text3,
            size: 11),
        const SizedBox(height: 14),
        Divider(height: 1, color: c.hairline),
        _sentHistory(agent, snapshot),
        SwitchListTile(
            contentPadding: EdgeInsets.zero,
            thumbColor: WidgetStateProperty.all(Colors.white),
            trackColor: WidgetStateProperty.resolveWith((states) =>
                states.contains(WidgetState.selected) ? c.mint : c.surface3),
            trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
            title: Text('Share location',
                style:
                    GoogleFonts.getFont('Geist', fontSize: 14, color: c.text)),
            value: !paused && !removing,
            onChanged: _busy || removing || agent.state != 'active'
                ? null
                : (value) => _action(() => _service.setSharing(agent, value))),
        if (agent.state == 'active') ...[
          GridButton(
              label: _gettingLocation
                  ? 'Getting location…'
                  : _sending
                      ? 'Sending location…'
                      : 'Send location now',
              icon: Icons.my_location_rounded,
              style: GridButtonStyle.secondary,
              onPressed: _busy || _sending || !canSend
                  ? null
                  : () async {
                      setState(() => _error = null);
                      await _sendLocations([agent], manual: true);
                    }),
          if (_gettingLocation)
            Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('GPS may take up to 30 seconds.',
                    style: GoogleFonts.getFont('Geist',
                        fontSize: 12, color: c.text2))),
          const SizedBox(height: 8),
        ],
        if (agent.state == 'approved' || agent.state == 'provisioning') ...[
          GridButton(
              label: 'Retry setup',
              style: GridButtonStyle.secondary,
              onPressed: _busy ? null : () => _pair(agent.id)),
          const SizedBox(height: 8),
        ],
        GridButton(
            label: removing ? 'Retry removal' : 'Remove agent',
            style: GridButtonStyle.danger,
            onPressed: _busy ? null : () => _remove(agent)),
      ]),
    );
  }

  Widget _sentHistory(LinkedAgent agent, Map<String, dynamic>? snapshot) {
    final c = context.gridColors;
    final expanded = _expandedHistory.contains(agent.id);
    final history = _history[agent.id] ?? [];
    final controller =
        _historyControllers.putIfAbsent(agent.id, ScrollController.new);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text('Recent locations',
            style: GoogleFonts.getFont('Geist',
                fontSize: 14, fontWeight: FontWeight.w500, color: c.text)),
        subtitle: Text(
            snapshot == null
                ? 'No location sent from this phone yet'
                : 'Last sent ${TimeAgoFormatter.format(snapshot['sent_at'] as String?)}',
            style: GoogleFonts.getFont('Geist', fontSize: 12, color: c.text2)),
        trailing: Icon(
            expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
            color: c.text3),
        onTap: () => setState(() {
          if (expanded) {
            _expandedHistory.remove(agent.id);
          } else {
            _expandedHistory.add(agent.id);
          }
        }),
      ),
      if (expanded) ...[
        Text('Sent updates are encrypted. This does not confirm the agent read them.',
            style: GoogleFonts.getFont('Geist', fontSize: 12, color: c.text2)),
        const SizedBox(height: 10),
        GridMono('LAST 24 HOURS · UP TO 100 UPDATES', color: c.text3, size: 10),
        const SizedBox(height: 10),
        if (history.isEmpty)
          Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Text('No locations sent in the last 24 hours.',
                  style: GoogleFonts.getFont('Geist',
                      fontSize: 13, color: c.text2)))
        else
          Container(
            constraints: const BoxConstraints(maxHeight: 240),
            decoration: BoxDecoration(
                color: c.surface2,
                borderRadius: BorderRadius.circular(GridTokens.rMd)),
            clipBehavior: Clip.antiAlias,
            child: Scrollbar(
              controller: controller,
              thumbVisibility: history.length > 3,
              child: ListView.separated(
                key: ValueKey('agent-history-${agent.id}'),
                controller: controller,
                primary: false,
                shrinkWrap: true,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                itemCount: history.length,
                separatorBuilder: (_, __) =>
                    Divider(height: 1, color: c.hairline),
                itemBuilder: (context, index) {
                  final entry = history[index];
                  final point =
                      MessageParser().parseLocationMessage({'content': entry});
                  final sent =
                      DateTime.parse(entry['sent_at'] as String).toLocal();
                  final time = MaterialLocalizations.of(context)
                      .formatTimeOfDay(TimeOfDay.fromDateTime(sent),
                          alwaysUse24HourFormat:
                              MediaQuery.alwaysUse24HourFormatOf(context));
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                              point == null
                                  ? 'Location sent'
                                  : '${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}',
                              style: GoogleFonts.getFont('Geist Mono',
                                  fontSize: 12, color: c.text)),
                          const SizedBox(height: 4),
                          Text(
                              'Sent $time · ${TimeAgoFormatter.format(entry['sent_at'] as String?)}'
                              '${entry['accuracy'] is num ? ' · ±${(entry['accuracy'] as num).round()} m' : ''}',
                              style: GoogleFonts.getFont('Geist',
                                  fontSize: 11, color: c.text2)),
                        ]),
                  );
                },
              ),
            ),
          ),
        Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 14),
            child: Text(
                'Sent from this phone. Delivery does not confirm the agent read it.',
                style: GoogleFonts.getFont('Geist',
                    fontSize: 11, height: 1.4, color: c.text3))),
      ],
    ]);
  }
}

class AgentPairingScanner extends StatefulWidget {
  const AgentPairingScanner({super.key});
  @override
  State<AgentPairingScanner> createState() => _AgentPairingScannerState();
}

class _AgentPairingScannerState extends State<AgentPairingScanner> {
  final _key = GlobalKey(debugLabel: 'Agent QR');
  QRViewController? _controller;
  StreamSubscription<Barcode>? _subscription;
  bool _scanned = false;
  String? _error;

  @override
  void dispose() {
    _subscription?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: context.gridColors.bg,
        appBar: _agentAppBar(context, 'Scan agent code'),
        body: SafeArea(
            top: false,
            child: Column(children: [
              Expanded(
                  child: QRView(
                      key: _key,
                      onQRViewCreated: (controller) {
                        _controller = controller;
                        _subscription =
                            controller.scannedDataStream.listen((barcode) {
                          if (_scanned || !mounted) return;
                          final id = parseAgentPairingQr(barcode.code ?? '');
                          if (id == null) {
                            setState(() => _error =
                                'Scan the pairing code displayed by your Grid agent connector.');
                            return;
                          }
                          _scanned = true;
                          controller.pauseCamera();
                          if (context.mounted) Navigator.pop(context, id);
                        });
                      })),
              Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                      _error ??
                          'Scan the QR code in your agent’s terminal or on your computer.',
                      style: GoogleFonts.getFont('Geist',
                          color: context.gridColors.text2, height: 1.5))),
            ])),
      );
}

AppBar _agentAppBar(BuildContext context, String title,
        {List<Widget>? actions}) =>
    AppBar(
      actions: actions,
      backgroundColor: context.gridColors.bg,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: true,
      title: Text(title,
          style: GoogleFonts.getFont('Geist',
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: context.gridColors.text,
              letterSpacing: -0.01)),
      leading: IconButton(
          tooltip: 'Back',
          icon: Icon(Icons.arrow_back_ios_new_rounded,
              color: context.gridColors.text, size: 20),
          onPressed: () => Navigator.of(context).maybePop()),
    );
