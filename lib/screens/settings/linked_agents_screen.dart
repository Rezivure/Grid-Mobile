import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:maplibre_gl/maplibre_gl.dart' as ml;
import 'package:provider/provider.dart';
import 'package:qr_code_scanner_plus/qr_code_scanner_plus.dart';

import '../../blocs/contacts/contacts_bloc.dart';
import '../../blocs/contacts/contacts_event.dart';
import '../../services/linked_agent_service.dart';
import '../../services/local_geocoder.dart';
import '../../services/location_manager.dart';
import '../../services/room_service.dart';
import '../../services/sharing_state_notifier.dart';
import '../../styles/grid_colors.dart';
import '../../utilities/message_parser.dart';
import '../../utilities/time_ago_formatter.dart';
import '../../widgets/grid/grid_button.dart';
import '../../widgets/grid/grid_mono.dart';
import '../map/grid_map_style.dart';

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
  final Map<String, String?> _places = {};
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
    super.dispose();
  }

  Future<void> _load() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final previous = {for (final a in _agents) a.id: a.state};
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
          final snapshot = _lastSent[agent.id];
          final point = snapshot == null
              ? null
              : MessageParser().parseLocationMessage({'content': snapshot});
          _places[agent.id] = point == null
              ? null
              : await LocalGeocoder.instance
                  .lookup(point.latitude, point.longitude);
        } catch (_) {
          _lastSent[agent.id] = null;
        }
      }
      if (mounted &&
          _agents.any(
              (a) => a.state == 'active' && previous[a.id] == 'approved')) {
        await context.read<LocationManager>().grabLocationAndPing();
        for (final agent
            in _agents.where((a) => a.state == 'active' && a.roomId != null)) {
          await _rooms.updateSingleRoom(agent.roomId!);
        }
      }
    } finally {
      _refreshing = false;
      if (mounted) setState(() => _loading = false);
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
        final approved = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
                  title: Text('Connect ${pending.name}?'),
                  scrollable: true,
                  content: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                            'Check that this code matches the one displayed by your agent.'),
                        const SizedBox(height: 16),
                        GridMono(pending.confirmationCode, size: 28),
                        const SizedBox(height: 16),
                        const Text(
                            'Allow this agent to read your precise location, accuracy, and timestamps '
                            'while sharing is enabled, including in the background when your phone permits it. '
                            'This lets the agent provide location-aware assistance. '
                            'Your AI provider may receive and retain locations when the agent uses them. '
                            'Any agent allowed to use this Grid connection can access your shared locations. '
                            'You can pause or remove access here. Locations already received cannot be recalled.'),
                      ]),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('Cancel')),
                    TextButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('Allow location access')),
                  ],
                ));
        if (approved != true) return;
        final agent = await _service.approve(id);
        final roomId = await _rooms.createAgentRoom(agent);
        await _service.bindRoom(id, roomId);
        if (mounted) context.read<ContactsBloc>().add(RefreshContacts());
      });

  Future<void> _remove(LinkedAgent agent) async {
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: Text('Remove ${agent.name}?'),
              content: const Text(
                  'This stops future location access. Locations the agent already received cannot be recalled.'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('Cancel')),
                TextButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('Remove agent')),
              ],
            ));
    if (confirmed != true || !mounted) return;
    await _action(() async {
      await _service.remove(agent.id);
      if (agent.roomId != null) await _rooms.leaveRoom(agent.roomId!);
      if (mounted) context.read<ContactsBloc>().add(RefreshContacts());
    });
  }

  @override
  Widget build(BuildContext context) {
    final globallyPaused = context.watch<SharingStateNotifier>().isPaused;
    return Scaffold(
      backgroundColor: context.gridColors.surface,
      appBar: AppBar(title: const Text('Linked agents')),
      body: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(18),
            children: [
              const Text(
                  'Give your personal agent access to your location. You approve each connection here.'),
              const SizedBox(height: 18),
              GridButton(
                  label: 'Connect an agent',
                  icon: Icons.qr_code_scanner,
                  onPressed: _busy ? null : _scan),
              if (_busy || _loading)
                const Padding(
                    padding: EdgeInsets.all(16),
                    child: LinearProgressIndicator()),
              if (_error != null)
                Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text(_error!,
                        style: TextStyle(color: context.gridColors.danger))),
              if (!_loading && _agents.isEmpty)
                const Padding(
                    padding: EdgeInsets.symmetric(vertical: 32),
                    child: Text(
                        'No linked agents yet. Set up the Grid MCP connector or OpenClaw plugin, then scan its pairing code.')),
              for (final agent in _agents) _card(agent, globallyPaused),
            ],
          )),
    );
  }

  Widget _card(LinkedAgent agent, bool globallyPaused) {
    final removing = _removing.contains(agent.id) || agent.state == 'revoking';
    final paused = _blocked.contains(agent.id) || !agent.sharing;
    final status = removing
        ? 'Removal pending'
        : agent.state != 'active'
            ? 'Waiting for agent'
            : globallyPaused
                ? 'Grid sharing paused'
                : paused
                    ? 'Paused'
                    : 'Sharing';
    final snapshot = _lastSent[agent.id];
    return Card(
        margin: const EdgeInsets.only(top: 16),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.smart_toy_outlined),
              const SizedBox(width: 10),
              Expanded(
                  child: Text(agent.name,
                      style: Theme.of(context).textTheme.titleMedium)),
              const GridMono('Agent', size: 10)
            ]),
            const SizedBox(height: 8),
            Text(status),
            Text(
                'Linked ${agent.createdAt.toLocal().toString().split(' ').first}'),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Last location sent'),
              subtitle: Text(snapshot == null
                  ? 'No confirmed update on this phone yet'
                  : '${_places[agent.id] ?? 'View location'} · ${TimeAgoFormatter.format(snapshot['sent_at'] as String?)}'),
              trailing:
                  snapshot == null ? null : const Icon(Icons.chevron_right),
              onTap: snapshot == null
                  ? null
                  : () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => AgentLocationPreview(
                              name: agent.name, snapshot: snapshot))),
            ),
            SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Share location'),
                value: !paused && !removing,
                onChanged: _busy || removing || agent.state != 'active'
                    ? null
                    : (value) =>
                        _action(() => _service.setSharing(agent, value))),
            if (agent.state == 'approved' || agent.state == 'provisioning')
              TextButton(
                  onPressed: _busy ? null : () => _pair(agent.id),
                  child: const Text('Retry setup')),
            GridButton(
                label: removing ? 'Retry removal' : 'Remove agent',
                style: GridButtonStyle.danger,
                onPressed: _busy ? null : () => _remove(agent)),
          ]),
        ));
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
        appBar: AppBar(title: const Text('Scan agent code')),
        body: Column(children: [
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
                  _error ?? 'Your agent displays this code on your computer.')),
        ]),
      );
}

class AgentLocationPreview extends StatelessWidget {
  const AgentLocationPreview(
      {super.key, required this.name, required this.snapshot});
  final String name;
  final Map<String, dynamic> snapshot;

  @override
  Widget build(BuildContext context) {
    final position =
        MessageParser().parseLocationMessage({'content': snapshot});
    return Scaffold(
        appBar: AppBar(title: Text('Last sent to $name')),
        body: Column(children: [
          if (position != null)
            Expanded(
                child: Stack(alignment: Alignment.center, children: [
              ml.MapLibreMap(
                styleString: buildGridMapStyle(
                    dark: Theme.of(context).brightness == Brightness.dark),
                initialCameraPosition: ml.CameraPosition(
                    target: ml.LatLng(position.latitude, position.longitude),
                    zoom: 14),
                scrollGesturesEnabled: false,
                zoomGesturesEnabled: false,
                rotateGesturesEnabled: false,
                tiltGesturesEnabled: false,
                myLocationEnabled: false,
              ),
              const Icon(Icons.location_pin, size: 40),
            ])),
          Padding(
              padding: const EdgeInsets.all(20),
              child: Column(children: [
                if (position != null)
                  Text(
                      '${position.latitude.toStringAsFixed(5)}, ${position.longitude.toStringAsFixed(5)}'),
                Text('Captured: ${snapshot['captured_at'] ?? 'Unknown'}'),
                Text('Sent: ${snapshot['sent_at'] ?? 'Unknown'}'),
                if (position?.accuracy != null)
                  Text('Accuracy: ±${position!.accuracy!.round()} m'),
                const SizedBox(height: 8),
                const Text(
                    'This confirms the update was sent. It does not confirm the agent read it.'),
              ])),
        ]));
  }
}
