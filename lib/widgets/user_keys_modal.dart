// lib/widgets/user_keys_modal.dart

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:grid_frontend/l10n/l10n.dart';
import 'package:grid_frontend/services/database_service.dart';
import 'package:grid_frontend/services/in_app_notifier.dart';
import 'package:grid_frontend/services/user_service.dart';
import 'package:grid_frontend/repositories/user_keys_repository.dart';

class UserKeysModal extends StatelessWidget {
  final String userId;
  final bool approvedKeys;
  final UserService userService;
  final UserKeysRepository userKeysRepository;

  UserKeysModal({
    required this.userId,
    required this.approvedKeys,
    required this.userService,
    required this.userKeysRepository
  });

  Future<Map<String, dynamic>?> _fetchDeviceKeys(BuildContext context) async {
    return await userKeysRepository.getKeysByUserId(userId);
  }

  void approveKeys(BuildContext context) async {
    final l10n = context.l10n;
    try {
      print("attemping to approve keys for ${this.userId}");
      await userKeysRepository.updateApprovedKeys(this.userId, true);

      // Notify the parent widget that keys were approved
      Navigator.of(context).pop(true);

      InAppNotifier.instance.show(
        title: l10n.contactsKeysVerifiedTitle,
        message: l10n.contactsKeysVerifiedMessage,
        variant: InAppNotificationVariant.success,
      );
    } catch (e) {
      InAppNotifier.instance.show(
        title: l10n.contactsKeysVerifyFailed,
        message: l10n.contactsPleaseTryAgain,
        variant: InAppNotificationVariant.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurfaceColor = theme.colorScheme.onSurface;
    final surfaceColor = theme.colorScheme.surface;

    return AlertDialog(
      title: Text(context.l10n.contactsSafetyNumber),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(height: 10),
          Row(
            children: [
              Icon(
                approvedKeys ? Icons.lock : Icons.lock_open,
                color: approvedKeys ? Colors.green : Colors.red,
              ),
              SizedBox(width: 8),
              Text(
                approvedKeys ? context.l10n.contactsKeysVerified : context.l10n.contactsSafetyNumberChanged,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: approvedKeys ? Colors.green : Colors.red,
                ),
              ),
            ],
          ),
          SizedBox(height: 10),
          Text(
            approvedKeys
                ? context.l10n.contactsKeysVerifiedBody
                : context.l10n.contactsKeysChangedBody,
            style: TextStyle(fontSize: 14),
          ),
          SizedBox(height: 10),
          if (!approvedKeys)
            FutureBuilder<Map<String, dynamic>?>(
              future: _fetchDeviceKeys(context),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return CircularProgressIndicator();
                } else if (snapshot.hasError) {
                  return Text(
                    context.l10n.contactsDeviceKeysLoadError,
                    style: TextStyle(color: Colors.red),
                  );
                } else if (!snapshot.hasData || snapshot.data == null) {
                  return Text(
                    context.l10n.contactsNoDeviceKeys,
                    style: TextStyle(color: Colors.grey),
                  );
                } else {
                  final deviceKeys = snapshot.data!;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: deviceKeys.keys.map((deviceId) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4.0),
                        child: Text(
                          context.l10n.contactsDeviceId(deviceId),
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                      );
                    }).toList(),
                  );
                }
              },
            ),
        ],
      ),
      actions: [
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: surfaceColor,
            foregroundColor: Colors.red,
          ),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.l10n.commonClose),
        ),
        if (!approvedKeys)
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: onSurfaceColor,
              foregroundColor: surfaceColor,
            ),
            onPressed: () {
              approveKeys(context);
            },
            child: Text(context.l10n.contactsVerifyKeys),
          ),
      ],
    );
  }
}
