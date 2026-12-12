import 'package:flutter/widgets.dart';
import 'package:matrix/matrix.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../blocs/avatar/avatar_bloc.dart';
import '../blocs/avatar/avatar_event.dart';
import '../blocs/contacts/contacts_bloc.dart';
import '../blocs/contacts/contacts_event.dart';
import '../blocs/groups/groups_bloc.dart';
import '../blocs/groups/groups_event.dart';
import '../blocs/map/map_bloc.dart';
import '../blocs/map/map_event.dart';
import '../providers/auth_provider.dart';
import '../providers/user_location_provider.dart';
import '../screens/map/grid_map_style.dart';
import 'account_deletion_service.dart';
import 'avatar_cache_service.dart';
import 'database_service.dart';
import 'location_manager.dart';
import 'secure_storage_provider.dart';
import 'sync_manager.dart';

/// Captures dependencies before navigation so cleanup never reads a disposed
/// screen's context. Call only after an explicit server deletion receipt.
class AccountDeletionCleanup {
  AccountDeletionCleanup({
    required this.userId,
    required this.activeUserId,
    required this.steps,
  });

  final String userId;
  final String? Function() activeUserId;
  final List<Future<void> Function()> steps;

  factory AccountDeletionCleanup.fromContext(
      BuildContext context, String userId) {
    final client = context.read<Client>();
    final location = context.read<LocationManager>();
    final sync = context.read<SyncManager>();
    final database = context.read<DatabaseService>();
    final auth = context.read<AuthProvider>();
    final locations = context.read<UserLocationProvider>();
    final avatars = context.read<AvatarBloc>();
    final contacts = context.read<ContactsBloc>();
    final groups = context.read<GroupsBloc>();
    final map = context.read<MapBloc>();
    return AccountDeletionCleanup(
      userId: userId,
      activeUserId: () => client.userID,
      steps: [
        location.stopTracking,
        sync.clearSessionForDeletion,
        () async {
          await client.clear();
          await auth.clearLocalSession();
        },
        database.deleteAndReinitialize,
        () async {
          await AvatarCacheService().clear();
          locations.clearAllLocations();
          avatars.add(ClearAvatarCache());
        },
        () async {
          // Keep the device database key and retry capability. All other
          // secure entries belong to the deleted session (avatars, map tokens).
          for (final storage in [
            SecureStorageProvider.instance(),
            SecureStorageProvider.legacyInstance()
          ]) {
            final values = await storage.readAll();
            for (final key in values.keys) {
              if (key != 'encryptionKey' && key != AccountDeletionStore.key) {
                await storage.delete(key: key);
              }
            }
          }
        },
        () async {
          final preferences = await SharedPreferences.getInstance();
          await preferences.clear();
          applySavedMapsUrl(preferences);
          contacts.add(RefreshContacts());
          groups.add(RefreshGroups());
          map.add(MapLoadUserLocations());
        },
      ],
    );
  }

  Future<void> run() async {
    final current = activeUserId();
    if (current != null && current != userId) {
      throw const AccountDeletionException(
          'Another account is signed in. Its data was not changed.');
    }
    var failed = false;
    for (final step in steps) {
      // Do not stop halfway and leave old tokens if another cleanup step fails.
      try {
        final current = activeUserId();
        if (current != null && current != userId) {
          throw const AccountDeletionException(
              'Another account is signed in. Its data was not changed.');
        }
        await step();
      } on AccountDeletionException {
        rethrow;
      } catch (_) {
        failed = true;
      }
    }
    if (failed) {
      throw const AccountDeletionException(
          'Your account is deleted. Please retry to finish clearing this device.');
    }
  }
}
