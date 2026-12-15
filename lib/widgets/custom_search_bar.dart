import 'package:flutter/material.dart';
import 'package:grid_frontend/l10n/l10n.dart';

class CustomSearchBar extends StatelessWidget {
  final TextEditingController controller;
  final String? hintText;

  CustomSearchBar({required this.controller, this.hintText});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(8.0),
      child: Container(
        height: 40.0, // Adjust the height as needed
        child: TextField(
          controller: controller,
          decoration: InputDecoration(
            hintText: hintText ?? context.l10n.contactsSearchHint,
            prefixIcon: Icon(Icons.search),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8.0),
              borderSide: BorderSide.none,
            ),
            filled: true,
            contentPadding: EdgeInsets.all(8.0),
          ),
        ),
      ),
    );
  }
}
