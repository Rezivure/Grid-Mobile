import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';
import 'package:grid_frontend/blocs/avatar/avatar_bloc.dart';
import 'package:grid_frontend/blocs/avatar/avatar_event.dart';
import 'package:grid_frontend/blocs/avatar/avatar_state.dart';
import 'package:grid_frontend/blocs/contacts/contacts_bloc.dart';
import 'package:grid_frontend/blocs/contacts/contacts_event.dart';
import 'package:grid_frontend/blocs/contacts/contacts_state.dart';
import 'package:grid_frontend/blocs/groups/groups_bloc.dart';
import 'package:grid_frontend/blocs/groups/groups_event.dart';
import 'package:grid_frontend/blocs/groups/groups_state.dart';
import 'package:grid_frontend/l10n/l10n.dart';
import 'package:grid_frontend/models/contact_display.dart';
import 'package:grid_frontend/models/room.dart';
import 'package:grid_frontend/providers/user_location_provider.dart';
import 'package:grid_frontend/repositories/sharing_preferences_repository.dart';
import 'package:grid_frontend/services/room_service.dart';
import 'package:grid_frontend/services/user_device_status_cache.dart';
import 'package:grid_frontend/styles/grid_colors.dart';
import 'package:grid_frontend/widgets/contact_profile_modal.dart';

class TestContacts extends MockBloc<ContactsEvent, ContactsState>
    implements ContactsBloc {}

class TestGroups extends MockBloc<GroupsEvent, GroupsState>
    implements GroupsBloc {}

class TestAvatars extends MockBloc<AvatarEvent, AvatarState>
    implements AvatarBloc {}

class TestRooms extends Mock implements RoomService {}

class TestClient extends Mock implements matrix.Client {}

class TestPreferences extends Mock implements SharingPreferencesRepository {}

class TestLocations extends Mock implements UserLocationProvider {}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    dotenv.testLoad(
        fileInput:
            'MATRIX_SERVER_URL=https://matrix.test\nHOMESERVER=matrix.test');
    // Use a bundled test font for layout, with no runtime font downloads.
    final bytes = await rootBundle.load('assets/fonts/fontawesome-webfont.ttf');
    final names = [
      for (final family in ['Geist', 'GeistMono'])
        for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
          '$family-$weight.ttf'
    ];
    GoogleFonts.config.allowRuntimeFetching = false;
    binding.defaultBinaryMessenger.setMockMessageHandler('flutter/assets',
        (message) async {
      final key = const StringCodec().decodeMessage(message);
      if (key == 'AssetManifest.bin') {
        return const StandardMessageCodec().encodeMessage({
          for (final name in names)
            name: [
              {'asset': name}
            ],
        });
      }
      if (names.contains(key)) return bytes;
      return null;
    });
  });
  tearDownAll(() => binding.defaultBinaryMessenger
      .setMockMessageHandler('flutter/assets', null));

  testWidgets(
      'an existing direct friend becomes visible after contacts sync, even with no matching room name',
      (tester) async {
    final contact = ContactDisplay(
        userId: '@friend:test', displayName: 'Friend', lastSeen: '');
    final contacts = TestContacts(),
        groups = TestGroups(),
        avatars = TestAvatars();
    final rooms = TestRooms(),
        client = TestClient(),
        preferences = TestPreferences();
    final locations = TestLocations();
    final updates = StreamController<ContactsState>();
    whenListen(contacts, updates.stream, initialState: ContactsInitial());
    when(() => contacts.directContactFor(contact.userId)).thenReturn(null);
    when(() => groups.state).thenReturn(GroupsLoaded([
      Room(
          roomId: '!group:test',
          name: 'Grid:Group:0:Friends:@me:test',
          isGroup: true,
          lastActivity: '',
          members: [contact.userId],
          expirationTimestamp: 0)
    ]));
    when(() => groups.stream).thenAnswer((_) => const Stream.empty());
    when(() => avatars.state).thenReturn(const AvatarState());
    when(() => avatars.stream).thenAnswer((_) => const Stream.empty());
    when(() => rooms.client).thenReturn(client);
    when(() => client.rooms).thenReturn([]);
    when(() => rooms.getMyUserId()).thenReturn('@me:test');
    when(() => rooms.getMyHomeserver()).thenReturn('https://matrix.test');
    when(() => rooms.getUserDeviceKeys(any())).thenReturn({});
    when(() => preferences.getSharingPreferences(any(), any()))
        .thenAnswer((_) async => null);
    await tester.pumpWidget(MultiProvider(
        providers: [
          BlocProvider<ContactsBloc>.value(value: contacts),
          BlocProvider<GroupsBloc>.value(value: groups),
          BlocProvider<AvatarBloc>.value(value: avatars),
          ChangeNotifierProvider<UserLocationProvider>.value(value: locations),
          ChangeNotifierProvider<UserDeviceStatusCache>.value(
              value: UserDeviceStatusCache.instance),
        ],
        child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(extensions: [GridColors.light()]),
            home: Scaffold(
                body: ContactProfileModal(
                    contact: contact,
                    roomService: rooms,
                    sharingPreferencesRepo: preferences,
                    fromMapTap: true)))));
    await tester.pumpAndSettle();
    expect(find.text('Send friend request'), findsOneWidget);
    when(() => contacts.directContactFor(contact.userId)).thenReturn(contact);
    // A filtered contacts list must not hide the saved direct relationship.
    updates.add(ContactsLoaded([]));
    await tester.pumpAndSettle();
    expect(find.text('Send friend request'), findsNothing);
    expect(find.text('Sharing with Friend'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await updates.close();
  });
}
