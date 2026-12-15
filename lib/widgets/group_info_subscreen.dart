// group_info_subscreen.dart
import 'package:flutter/material.dart';
import 'package:grid_frontend/l10n/l10n.dart';

class GroupInfoSubscreen extends StatelessWidget {
  final String groupName;
  final VoidCallback onBack;
  final ScrollController scrollController;

  GroupInfoSubscreen({
    required this.groupName,
    required this.onBack,
    required this.scrollController,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Column(
      children: [
        ListTile(
          leading: Icon(Icons.arrow_back),
          title: Text(context.l10n.commonBack),
          onTap: onBack,
        ),
        Text(
          groupName,
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
        ),
        Expanded(
          child: ListView.builder(
            controller: scrollController,
            itemCount: 5, // Mock number of group members, replace with actual data
            itemBuilder: (context, index) {
              return ListTile(
                title: Text(context.l10n.groupsPlaceholderMember(index)),
              );
            },
          ),
        ),
      ],
    );
  }
}
