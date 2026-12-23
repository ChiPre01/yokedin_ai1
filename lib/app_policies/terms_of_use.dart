
import 'package:flutter/material.dart';
import 'package:yoked_in/app_policies/policy_dialog.dart';

class TermsOfUse extends StatelessWidget {
  const TermsOfUse({super.key});

  void _showPolicy(BuildContext context, String fileName) {
    showDialog<void>(
      context: context,
      builder: (context) {
        return PolicyDialog(
          mdFileName: fileName,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: 12,
        vertical: 8,
      ),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            'By continuing, you agree to our ',
            style: theme.textTheme.bodySmall,
            textAlign: TextAlign.center,
          ),
          TextButton(
            onPressed: () => _showPolicy(
              context,
              'terms_and_conditions.md',
            ),
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              'Terms & Conditions',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                decoration: TextDecoration.underline,
              ),
            ),
          ),
          Text(
            ' and ',
            style: theme.textTheme.bodySmall,
          ),
          TextButton(
            onPressed: () => _showPolicy(
              context,
              'privacy_policy.md',
            ),
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              'Privacy Policy',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                decoration: TextDecoration.underline,
              ),
            ),
          ),
          Text(
            '.',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}