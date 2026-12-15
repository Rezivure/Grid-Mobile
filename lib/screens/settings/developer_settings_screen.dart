import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:grid_frontend/l10n/l10n.dart';
import 'package:grid_frontend/services/debug_log_service.dart';

class DeveloperSettingsScreen extends StatefulWidget {
  const DeveloperSettingsScreen({Key? key}) : super(key: key);

  @override
  State<DeveloperSettingsScreen> createState() => _DeveloperSettingsScreenState();
}

class _DeveloperSettingsScreenState extends State<DeveloperSettingsScreen> {
  final _endpointController = TextEditingController();
  bool _enabled = false;
  bool _testing = false;
  bool? _testOk;

  @override
  void initState() {
    super.initState();
    final service = DebugLogService.instance;
    _enabled = service.enabled;
    _endpointController.text = service.endpoint ?? 'http://100.83.161.78:9999/logs';
  }

  @override
  void dispose() {
    _endpointController.dispose();
    super.dispose();
  }

  Future<void> _testConnection() async {
    setState(() { _testing = true; _testOk = null; });
    // Save endpoint first
    await DebugLogService.instance.setEndpoint(_endpointController.text.trim());
    final success = await DebugLogService.instance.testConnection();
    setState(() {
      _testing = false;
      _testOk = success;
    });
  }

  void _openDashboard() {
    final endpoint = _endpointController.text.trim();
    final dashboardUrl = endpoint.replaceAll('/logs', '');
    launchUrl(Uri.parse(dashboardUrl), mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.settingsDevSettingsTitle)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Enable toggle
          SwitchListTile(
            title: Text(context.l10n.settingsDevEnableDebugLogging),
            subtitle: Text(_enabled ? context.l10n.settingsDevLogsBeingSent : context.l10n.settingsDevLoggingDisabled),
            value: _enabled,
            onChanged: (val) async {
              await DebugLogService.instance.setEnabled(val);
              setState(() { _enabled = val; });
            },
          ),
          const SizedBox(height: 16),

          // Endpoint field
          Text(context.l10n.settingsDevLogEndpointUrl, style: TextStyle(
            fontWeight: FontWeight.w600,
            color: colorScheme.onBackground.withOpacity(0.7),
          )),
          const SizedBox(height: 8),
          TextField(
            controller: _endpointController,
            decoration: InputDecoration(
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              hintText: 'http://100.83.161.78:9999/logs',
            ),
            onChanged: (val) {
              DebugLogService.instance.setEndpoint(val.trim());
            },
          ),
          const SizedBox(height: 16),

          // Buttons
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _testing ? null : _testConnection,
                  icon: _testing
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.network_check),
                  label: Text(context.l10n.settingsDevTestConnection),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _openDashboard,
                  icon: const Icon(Icons.open_in_browser),
                  label: Text(context.l10n.settingsDevViewDashboard),
                ),
              ),
            ],
          ),

          if (_testOk != null) ...[
            const SizedBox(height: 12),
            Text(
              _testOk!
                  ? context.l10n.settingsDevConnectedSuccessfully
                  : context.l10n.settingsDevConnectionFailed,
              style: TextStyle(
                color: _testOk! ? Colors.green : Colors.red,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],

          const SizedBox(height: 24),
          // Status
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: colorScheme.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: colorScheme.outline.withOpacity(0.2)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(context.l10n.settingsDevStatus, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                const SizedBox(height: 8),
                Text(_enabled ? context.l10n.settingsDevEnabledYes : context.l10n.settingsDevEnabledNo),
                Text(context.l10n.settingsDevEndpoint(_endpointController.text)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
