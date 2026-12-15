import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';

import 'package:grid_frontend/l10n/l10n.dart';

import '../models/sharing_preferences.dart';
import '../models/sharing_window.dart';
import '../repositories/sharing_preferences_repository.dart';
import '../services/in_app_notifier.dart';
import '../styles/grid_colors.dart';
import '../styles/tokens.dart';
import 'add_sharing_preferences_modal.dart';
import 'grid/grid_button.dart';
import 'grid/grid_mono.dart';
import 'grid/grid_segmented.dart';
import 'grid/grid_sheet.dart';

/// Bottom sheet that lists existing sharing windows for a group and lets
/// the user toggle, edit, or delete them, plus pause sharing entirely.
class GroupSharingWindowsModal extends StatefulWidget {
  final String roomId;
  final String groupName;
  final SharingPreferencesRepository sharingPreferencesRepository;

  const GroupSharingWindowsModal({
    super.key,
    required this.roomId,
    required this.groupName,
    required this.sharingPreferencesRepository,
  });

  @override
  State<GroupSharingWindowsModal> createState() =>
      _GroupSharingWindowsModalState();
}

class _GroupSharingWindowsModalState extends State<GroupSharingWindowsModal> {
  bool _isLoading = true;
  bool _activeSharing = true;
  List<SharingWindow> _windows = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final prefs = await widget.sharingPreferencesRepository
          .getSharingPreferences(widget.roomId, 'group');
      if (!mounted) return;
      setState(() {
        _activeSharing = prefs?.activeSharing ?? true;
        _windows = prefs?.shareWindows?.toList() ?? <SharingWindow>[];
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      InAppNotifier.instance.show(
        title: context.l10n.groupsWindowsLoadError,
        message: '$e',
        variant: InAppNotificationVariant.error,
      );
    }
  }

  Future<void> _persist({
    required bool activeSharing,
    required List<SharingWindow> windows,
  }) async {
    await widget.sharingPreferencesRepository.setSharingPreferences(
      SharingPreferences(
        targetId: widget.roomId,
        targetType: 'group',
        activeSharing: activeSharing,
        shareWindows: windows,
      ),
    );
  }

  Future<void> _toggleActiveSharing(bool v) async {
    final prev = _activeSharing;
    setState(() => _activeSharing = v);
    try {
      await _persist(activeSharing: v, windows: _windows);
      if (!mounted) return;
      InAppNotifier.instance.show(
        title: v
            ? context.l10n.groupsSharingResumed
            : context.l10n.groupsSharingPaused,
        message: v
            ? context.l10n.groupsSharingResumedMessage
            : context.l10n.groupsSharingPausedMessage,
        variant: InAppNotificationVariant.success,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _activeSharing = prev);
      InAppNotifier.instance.show(
        title: context.l10n.groupsSharingUpdateError,
        message: '$e',
        variant: InAppNotificationVariant.error,
      );
    }
  }

  Future<void> _toggleWindowActive(int index, bool v) async {
    final prev = _windows[index];
    final updated = SharingWindow(
      label: prev.label,
      days: prev.days,
      isAllDay: prev.isAllDay,
      startTime: prev.startTime,
      endTime: prev.endTime,
      isActive: v,
    );
    setState(() => _windows[index] = updated);
    try {
      await _persist(activeSharing: _activeSharing, windows: _windows);
    } catch (e) {
      if (!mounted) return;
      setState(() => _windows[index] = prev);
      InAppNotifier.instance.show(
        title: context.l10n.groupsWindowUpdateError,
        message: '$e',
        variant: InAppNotificationVariant.error,
      );
    }
  }

  Future<void> _deleteWindow(int index) async {
    final removed = _windows[index];
    setState(() => _windows.removeAt(index));
    try {
      await _persist(activeSharing: _activeSharing, windows: _windows);
      if (!mounted) return;
      InAppNotifier.instance.show(
        title: context.l10n.groupsWindowRemoved,
        message: context.l10n.groupsWindowRemovedMessage,
        variant: InAppNotificationVariant.success,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _windows.insert(index, removed));
      InAppNotifier.instance.show(
        title: context.l10n.groupsWindowDeleteError,
        message: '$e',
        variant: InAppNotificationVariant.error,
      );
    }
  }

  void _openAddOrEdit({SharingWindow? existing, int? index}) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (modalContext) {
        return Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.85,
          ),
          child: AddSharingPreferenceModal(
            initial: existing,
            onSave: (label, selectedDays, isAllDay, startTime, endTime) async {
              final next = SharingWindow(
                label: label,
                days: [
                  for (var i = 0; i < selectedDays.length; i++)
                    if (selectedDays[i]) i,
                ],
                isAllDay: isAllDay,
                startTime: (isAllDay || startTime == null)
                    ? null
                    : '${startTime.hour.toString().padLeft(2, '0')}:${startTime.minute.toString().padLeft(2, '0')}',
                endTime: (isAllDay || endTime == null)
                    ? null
                    : '${endTime.hour.toString().padLeft(2, '0')}:${endTime.minute.toString().padLeft(2, '0')}',
                isActive: existing?.isActive ?? true,
              );

              final isEdit = index != null;
              final prevList = List<SharingWindow>.from(_windows);
              setState(() {
                if (isEdit) {
                  _windows[index] = next;
                } else {
                  _windows.add(next);
                }
              });
              try {
                await _persist(
                  activeSharing: _activeSharing,
                  windows: _windows,
                );
                if (!mounted) return;
                InAppNotifier.instance.show(
                  title: isEdit
                      ? context.l10n.groupsWindowUpdated
                      : context.l10n.groupsWindowAdded,
                  message: isEdit
                      ? context.l10n.groupsWindowUpdatedMessage
                      : context.l10n.groupsWindowAddedMessage,
                  variant: InAppNotificationVariant.success,
                );
              } catch (e) {
                if (!mounted) return;
                setState(() => _windows = prevList);
                InAppNotifier.instance.show(
                  title: context.l10n.groupsWindowSaveError,
                  message: '$e',
                  variant: InAppNotificationVariant.error,
                );
              }
            },
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final subtitle = _isLoading
        ? context.l10n.groupsWindowsLoadingFor(widget.groupName)
        : context.l10n.groupsWindowsSubtitle(_windows.length, widget.groupName);
    return GridSheetContainer(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          GridSheetHeader(
            title: context.l10n.groupsSharingWindowsMenu,
            subtitle: subtitle,
          ),
          SizedBox(
            height: MediaQuery.of(context).size.height * 0.6,
            child: _isLoading
                ? _buildLoadingState()
                : _buildBody(),
          ),
          _buildFooter(),
        ],
      ),
    );
  }

  Widget _buildLoadingState() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(
              strokeWidth: 2.4,
              valueColor:
                  AlwaysStoppedAnimation<Color>(context.gridColors.mint),
            ),
          ),
          const SizedBox(height: 14),
          GridMono(
            context.l10n.groupsLoadingMono,
            size: 11,
            color: context.gridColors.text3,
            letterSpacing: 0.12,
          ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 4, 18, 0),
            child: _buildActiveSharingCard(),
          ),
          if (_windows.isEmpty)
            _buildEmptyState()
          else ...[
            GridSectionHeader(text: context.l10n.groupsWindowsSection),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 0),
              child: Container(
                decoration: BoxDecoration(
                  color: context.gridColors.surface,
                  borderRadius: BorderRadius.circular(GridTokens.rMd),
                  border: Border.all(color: context.gridColors.hairline),
                ),
                child: Column(
                  children: [
                    for (var i = 0; i < _windows.length; i++) ...[
                      _WindowTile(
                        window: _windows[i],
                        enabled: _activeSharing,
                        onTap: () => _openAddOrEdit(
                          existing: _windows[i],
                          index: i,
                        ),
                        onToggle: (v) => _toggleWindowActive(i, v),
                        onDelete: () => _deleteWindow(i),
                      ),
                      if (i < _windows.length - 1)
                        Divider(
                          height: 1,
                          thickness: 1,
                          color: context.gridColors.hairline,
                        ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildActiveSharingCard() {
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: context.gridColors.surface,
        borderRadius: BorderRadius.circular(GridTokens.rMd),
        border: Border.all(color: context.gridColors.hairline),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.groupsSharingActive,
                  style: GoogleFonts.getFont(
                    'Geist',
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: context.gridColors.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _activeSharing
                      ? context.l10n.groupsSharingActiveOn
                      : context.l10n.groupsSharingActiveOff,
                  style: GoogleFonts.getFont(
                    'Geist',
                    fontSize: 12,
                    color: context.gridColors.text2,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
          Switch.adaptive(
            value: _activeSharing,
            activeTrackColor: context.gridColors.mint,
            onChanged: _toggleActiveSharing,
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 36, 24, 12),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: context.gridColors.surface2,
                shape: BoxShape.circle,
                border: Border.all(color: context.gridColors.hairline),
              ),
              alignment: Alignment.center,
              child: Icon(
                Icons.schedule_rounded,
                size: 32,
                color: context.gridColors.text3,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              context.l10n.groupsWindowsEmptyTitle,
              textAlign: TextAlign.center,
              style: GoogleFonts.getFont(
                'Geist',
                fontSize: 16,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.01,
                color: context.gridColors.text,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              context.l10n.groupsWindowsEmptyBody,
              textAlign: TextAlign.center,
              style: GoogleFonts.getFont(
                'Geist',
                fontSize: 13,
                color: context.gridColors.text2,
                height: 1.35,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFooter() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      child: SizedBox(
        width: double.infinity,
        child: GridButton(
          label: context.l10n.groupsAddWindow,
          onPressed: () => _openAddOrEdit(),
        ),
      ),
    );
  }
}

class _WindowTile extends StatelessWidget {
  const _WindowTile({
    required this.window,
    required this.enabled,
    required this.onTap,
    required this.onToggle,
    required this.onDelete,
  });

  final SharingWindow window;
  final bool enabled;
  final VoidCallback onTap;
  final ValueChanged<bool> onToggle;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final summary = _summarise(context.l10n, window);
    final dim = !window.isActive || !enabled;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 6, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      window.label.isNotEmpty ? window.label : summary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.getFont(
                        'Geist',
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: dim
                            ? context.gridColors.text3
                            : context.gridColors.text,
                      ),
                    ),
                    if (window.label.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        summary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.getFont(
                          'Geist',
                          fontSize: 12,
                          color: context.gridColors.text3,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Switch.adaptive(
                value: window.isActive,
                activeTrackColor: context.gridColors.mint,
                onChanged: enabled ? onToggle : null,
              ),
              IconButton(
                icon: Icon(
                  Icons.delete_outline_rounded,
                  size: 18,
                  color: context.gridColors.text3,
                ),
                tooltip: context.l10n.groupsDeleteWindow,
                visualDensity: VisualDensity.compact,
                onPressed: onDelete,
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _summarise(AppLocalizations l10n, SharingWindow w) {
    final sorted = [...w.days]..sort();
    String daysPart;
    if (sorted.isEmpty) {
      daysPart = l10n.groupsWindowNoDays;
    } else if (sorted.length == 7) {
      daysPart = l10n.groupsWindowEveryDay;
    } else if (sorted.length == 5 && sorted.every((d) => d >= 0 && d <= 4)) {
      daysPart = l10n.groupsWindowWorkdays;
    } else if (sorted.length == 2 && sorted[0] == 5 && sorted[1] == 6) {
      daysPart = l10n.groupsWindowWeekends;
    } else {
      daysPart = sorted.map(_dayShort).join(', ');
    }
    final timePart = w.isAllDay
        ? l10n.groupsWindowAllDay
        : l10n.groupsWindowTimeRange(
            _fmtClock(w.startTime), _fmtClock(w.endTime));
    return l10n.groupsWindowSummary(daysPart, timePart);
  }

  /// Locale-aware short weekday name; [day] is 0 = Monday … 6 = Sunday.
  /// 1 Jan 2024 was a Monday.
  String _dayShort(int day) =>
      DateFormat.E().format(DateTime(2024, 1, 1 + (day % 7)));

  String _fmtClock(String? hhmm) {
    if (hhmm == null || hhmm.length < 4) return '';
    final parts = hhmm.split(':');
    final h = int.tryParse(parts[0]) ?? 0;
    final m = parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0;
    return DateFormat.jm().format(DateTime(2000, 1, 1, h, m));
  }
}
