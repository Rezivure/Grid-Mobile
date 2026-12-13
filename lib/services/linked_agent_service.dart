import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'secure_storage_provider.dart';

const agentRoomEvent = 'app.mygrid.agent';
final _agentUserPattern = RegExp(r'^@grid_agent_([a-f0-9]{32}):');

String? agentIdForUser(String userId) =>
    _agentUserPattern.firstMatch(userId)?.group(1);

String? parseAgentPairingQr(String text) {
  final uri = Uri.tryParse(text);
  if (uri == null ||
      uri.scheme != 'grid-agent' ||
      uri.host != 'pair' ||
      uri.userInfo.isNotEmpty ||
      uri.hasPort ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.pathSegments.length != 1) {
    return null;
  }
  final id = uri.pathSegments.single;
  return RegExp(r'^[a-f0-9]{32}$').hasMatch(id) ? id : null;
}

class LinkedAgent {
  LinkedAgent.fromJson(Map<String, dynamic> value)
      : id = value['id'] as String,
        name = value['name'] as String,
        userId = value['agent_user_id'] as String,
        roomId = value['room_id'] as String?,
        state = value['state'] as String,
        sharing = value['sharing_enabled'] == true,
        confirmationCode = value['confirmation_code'] as String,
        createdAt = DateTime.parse(value['created_at'] as String);

  final String id, name, userId, state, confirmationCode;
  final String? roomId;
  final bool sharing;
  final DateTime createdAt;
}

class LinkedAgentService {
  LinkedAgentService(this.client, {http.Client? httpClient, String? baseUrl})
      : _http = httpClient ?? http.Client(),
        _overrideBaseUrl = baseUrl;

  static String _agentApiUrl(Client client) {
    final server = client.homeserver;
    if (server == null ||
        server.scheme != 'https' ||
        server.userInfo.isNotEmpty ||
        server.hasQuery ||
        server.hasFragment) {
      throw StateError('Agent linking requires an HTTPS homeserver.');
    }
    return '${server.origin}/_grid/v1';
  }

  final Client client;
  final http.Client _http;
  final String? _overrideBaseUrl;
  String get _baseUrl => _overrideBaseUrl ?? _agentApiUrl(client);
  List<LinkedAgent>? _cached;
  DateTime? _fetchedAt;
  String? _checkedServer;
  Future<void> _sentWrites = Future.value();

  String _key(String kind) => 'linked_agents:$kind:${client.userID}';
  Set<String> _pending(SharedPreferences prefs, String kind) {
    final prefix = '${_key(kind)}:';
    return prefs
        .getKeys()
        .where((key) => key.startsWith(prefix) && prefs.getBool(key) == true)
        .map((key) => key.substring(prefix.length))
        .toSet();
  }

  Future<Map<String, dynamic>> _request(String method, String path,
      [Map<String, dynamic>? body]) async {
    final token = client.accessToken;
    if (token == null || client.userID == null) {
      throw StateError('Sign in to your Matrix account to manage agents.');
    }
    final baseUrl = _baseUrl;
    if (_checkedServer != baseUrl) {
      final discovery = http.Request('GET', Uri.parse('$baseUrl/capabilities'))
        ..followRedirects = false;
      final response = await _http
          .send(discovery)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 15));
      Map<String, dynamic>? capabilities;
      try {
        capabilities = jsonDecode(response.body) as Map<String, dynamic>;
      } catch (_) {/* A plain Synapse server may return a non-JSON 404. */}
      final modules = capabilities?['modules'];
      final agents = modules is Map ? modules['agents'] : null;
      if (response.statusCode != 200 ||
          capabilities?['version'] != 1 ||
          agents is! Map ||
          agents['version'] != 1) {
        throw StateError(
            'This homeserver does not support Grid agent linking. Ask its operator to install Grid Backend.');
      }
      _checkedServer = baseUrl;
    }
    final request = http.Request(method, Uri.parse('$baseUrl$path'))
      ..followRedirects = false;
    request.headers.addAll(
        {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'});
    if (body != null) request.body = jsonEncode(body);
    final response = await _http
        .send(request)
        .then(http.Response.fromStream)
        .timeout(const Duration(seconds: 15));
    final decoded = jsonDecode(response.body);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError(decoded is Map && decoded['detail'] is String
          ? decoded['detail'] as String
          : 'Could not update linked agents. Please retry.');
    }
    return Map<String, dynamic>.from(decoded as Map);
  }

  Future<LinkedAgent> preview(String id) async =>
      LinkedAgent.fromJson(await _request('GET', '/agent-pairings/$id'));

  Future<LinkedAgent> approve(String id) async => LinkedAgent.fromJson(
      await _request('POST', '/agent-pairings/$id/approve'));

  Future<void> bindRoom(String id, String roomId) async {
    await _request('PUT', '/agents/$id/room', {'room_id': roomId});
    _fetchedAt = null;
  }

  Future<List<LinkedAgent>> refresh() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final pending = _pending(prefs, 'removals');
    for (final id in pending) {
      try {
        await _request('DELETE', '/agents/$id');
        _fetchedAt = null;
        await prefs.remove('${_key('removals')}:$id');
        await _clearSent(id);
      } catch (_) {
        // Keep the local denial and retry when the server is reachable.
      }
    }
    final paused = _pending(prefs, 'paused');
    for (final id in paused.where((id) => !pending.contains(id))) {
      try {
        await _request('PATCH', '/agents/$id', {'sharing_enabled': false});
        _fetchedAt = null;
        await prefs.remove('${_key('paused')}:$id');
      } catch (_) {
        // Pause applies locally immediately, including while offline.
      }
    }
    final result = await _request('GET', '/agents');
    final rows = (result['agents'] as List).cast<Map<String, dynamic>>();
    await prefs.setString(_key('registry'), jsonEncode(rows));
    _cached = rows.map(LinkedAgent.fromJson).toList();
    _fetchedAt = DateTime.now();
    return _cached!;
  }

  Future<List<LinkedAgent>> cached() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key('registry'));
    if (raw == null) return [];
    return (jsonDecode(raw) as List)
        .map((value) => LinkedAgent.fromJson(Map<String, dynamic>.from(value)))
        .toList();
  }

  Future<Set<String>> locallyBlocked() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return {..._pending(prefs, 'paused'), ..._pending(prefs, 'removals')};
  }

  Future<Set<String>> pendingRemovals() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return _pending(prefs, 'removals');
  }

  Future<void> retryPendingChanges() async {
    if ((await locallyBlocked()).isEmpty) return;
    try {
      await refresh();
    } catch (_) {/* Retry on the next foreground tick. */}
  }

  Future<void> setSharing(LinkedAgent agent, bool sharing) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    if (!sharing) {
      await prefs.setBool('${_key('paused')}:${agent.id}', true);
    }
    await _request(
        'PATCH', '/agents/${agent.id}', {'sharing_enabled': sharing});
    _fetchedAt = null;
    await prefs.remove('${_key('paused')}:${agent.id}');
  }

  Future<void> remove(String id) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    await prefs.setBool('${_key('removals')}:$id', true);
    _fetchedAt = null;
    await _request('DELETE', '/agents/$id');
    await prefs.remove('${_key('removals')}:$id');
    await _clearSent(id);
  }

  Future<bool> canShare(Room room) async {
    try {
      await room.postLoad();
      if (room.getState(agentRoomEvent) == null) {
        // Upgrades do not move older markers into Matrix's preload cache.
        final legacyStates = await client.database
            .getUnimportantRoomEventStatesForRoom(
                client.importantStateEvents
                    .where((type) => type != agentRoomEvent)
                    .toList(),
                room);
        for (final state
            in legacyStates.where((s) => s.type == agentRoomEvent)) {
          room.setState(state);
        }
      }
      final metadata = room.getState(agentRoomEvent)?.content;
      final id = metadata?['id'];
      if (id is! String || metadata?['owner'] != client.userID) return false;
      if ((await locallyBlocked()).contains(id)) return false;
      if (_cached == null ||
          _fetchedAt == null ||
          DateTime.now().difference(_fetchedAt!) >
              const Duration(seconds: 30)) {
        await refresh();
      }
      final matches = _cached!.where((a) => a.id == id && a.roomId == room.id);
      if (matches.length != 1) return false;
      final agent = matches.single;
      final joined = (await room.requestParticipants())
          .where((p) => p.membership == Membership.join)
          .toList();
      return agent.state == 'active' &&
          agent.sharing &&
          room.encrypted &&
          metadata?['agent_user_id'] == agent.userId &&
          joined.length == 2 &&
          joined.any((p) => p.id == agent.userId) &&
          joined.any((p) => p.id == client.userID) &&
          !(await locallyBlocked()).contains(id);
    } catch (_) {
      return false; // Missing or unreachable consent never grants agent access.
    }
  }

  Future<void> recordSent(
      String id, Map<String, dynamic> content, String eventId) {
    final writing = _sentWrites.then((_) async {
      final history = await _readSentHistory(id);
      final snapshot = {
        ...agentLocationPayload(content),
        'event_id': eventId,
        'sent_at': DateTime.now().toUtc().toIso8601String(),
      };
      final storage = SecureStorageProvider.instance();
      await storage.write(key: _key('last:$id'), value: jsonEncode(snapshot));
      await storage.write(
          key: _key('history:$id'),
          value: jsonEncode([
            snapshot,
            ...history.where((entry) => entry['event_id'] != eventId),
          ].take(100).toList()));
    });
    _sentWrites = writing.catchError((_) {});
    return writing;
  }

  Future<List<Map<String, dynamic>>> sentHistory(String id) {
    final reading = _sentWrites.then((_) => _readSentHistory(id));
    _sentWrites =
        reading.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return reading;
  }

  Future<List<Map<String, dynamic>>> _readSentHistory(String id) async {
    final storage = SecureStorageProvider.instance();
    final raw = await storage.read(key: _key('history:$id'));
    final last = await lastSent(id);
    final cutoff = DateTime.now().subtract(const Duration(hours: 24));
    final seen = <String>{};
    final history = [
      if (last != null) last,
      if (raw != null)
        ...(jsonDecode(raw) as List)
            .map((entry) => Map<String, dynamic>.from(entry)),
    ].where((entry) {
      final sent = DateTime.tryParse(entry['sent_at'] as String? ?? '');
      final eventId = entry['event_id'];
      return sent != null &&
          !sent.isBefore(cutoff) &&
          eventId is String &&
          seen.add(eventId);
    }).toList()
      ..sort((a, b) => DateTime.parse(b['sent_at'] as String)
          .compareTo(DateTime.parse(a['sent_at'] as String)));
    final recent = history.take(100).toList();
    if (raw != null && raw != jsonEncode(recent)) {
      await storage.write(key: _key('history:$id'), value: jsonEncode(recent));
    }
    return recent;
  }

  Future<void> _clearSent(String id) {
    final clearing = _sentWrites.then((_) async {
      final storage = SecureStorageProvider.instance();
      await storage.delete(key: _key('last:$id'));
      await storage.delete(key: _key('history:$id'));
    });
    _sentWrites = clearing.catchError((_) {});
    return clearing;
  }

  Future<Map<String, dynamic>?> lastSent(String id) async {
    final raw =
        await SecureStorageProvider.instance().read(key: _key('last:$id'));
    return raw == null ? null : Map<String, dynamic>.from(jsonDecode(raw));
  }

  void dispose() => _http.close();
}

bool isAgentRoom(Room room) =>
    room.getState(agentRoomEvent) != null ||
    room.getParticipants().any((p) => agentIdForUser(p.id) != null);

Map<String, dynamic> agentLocationPayload(Map<String, dynamic> content) => {
      for (final key in [
        'msgtype',
        'body',
        'geo_uri',
        'timestamp',
        'captured_at',
        'accuracy',
        'gridv'
      ])
        if (content.containsKey(key)) key: content[key],
    };
