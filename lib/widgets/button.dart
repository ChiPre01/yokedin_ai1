import 'package:flutter/material.dart';
import 'package:yoked_in/theme/app_theme.dart';

/// The main action button. It takes its colours from the selected theme.
class MyButton extends StatelessWidget {
  final VoidCallback? onTab;
  final String buttonText;
  final Color? color;
  const MyButton({
    super.key,
    required this.onTab,
    required this.buttonText,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.maxFinite,
      child: FilledButton(
        style: color == null
            ? null
            : FilledButton.styleFrom(backgroundColor: color),
        onPressed: onTab,
        child: Text(
          buttonText,
          style: TextStyle(
            fontSize: 15.5,
            fontWeight: FontWeight.w600,
            color: context.colors.onPrimary,
          ),
        ),
      ),
    );
  }
}
