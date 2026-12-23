import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/app_policies/terms_of_use.dart';
import 'package:yoked_in/auth/auth_provider.dart';
import 'package:yoked_in/auth/auth_services.dart';
import 'package:yoked_in/auth/google_login_screen.dart';
import 'package:yoked_in/auth/user_login_screen.dart';
import 'package:yoked_in/helper/navigation_helper.dart';
import 'package:yoked_in/theme/app_theme.dart';
import 'package:yoked_in/widgets/button.dart';
import 'package:yoked_in/widgets/utilis.dart';

class SignupScreen extends ConsumerWidget {
  const SignupScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final formState = ref.watch(authFormProvider);
    final formNotifer = ref.read(authFormProvider.notifier);
    final authMethod = ref.read(authMethodProvider);
    void sigup() async {
      formNotifer.setLoading(true);
      final res = await authMethod.signUpUser(
        email: formState.email,
        password: formState.password,
        name: formState.name,
      );
      formNotifer.setLoading(false);
      if (res == "success" && context.mounted) {
        // Shown before unwinding: the toast lives in the app overlay, so it
        // survives the removed sign-up route.
        showAppSnackbar(
          context: context,
          type: SnackbarType.success,
          description: "Account created successfully",
        );

        // Signing up also signs the user in, so the app root switches to the
        // home screen by itself. Unwind the auth screens instead of pushing a
        // login screen the user no longer needs.
        Navigator.of(context, rootNavigator: true)
            .popUntil((route) => route.isFirst);
      } else {
        if (context.mounted) {
          showAppSnackbar(
            context: context,
            type: SnackbarType.error,
            description: res,
          );
        }
      }
    }

    double height = MediaQuery.of(context).size.height;
    final palette = context.palette;
    return Scaffold(
      body: SafeArea(
        child: ListView(
          children: [
            Stack(
              children: [
                Container(
                  height: height / 2.6,
                  width: double.maxFinite,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: palette.heroGradient,
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                  ),
                  child: Image.asset(
                    "assets/yokedinB1.jpg",
                    fit: BoxFit.cover,
                    errorBuilder: (context, error, stackTrace) =>
                        const SizedBox.shrink(),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(
                    height: 80,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          palette.background.withValues(alpha: 0),
                          palette.background,
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 6, 22, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Create your account',
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.5,
                      color: palette.text,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'It only takes a moment',
                    style: TextStyle(fontSize: 13.5, color: palette.muted),
                  ),
                  const SizedBox(height: 22),
                  TextField(
                    autocorrect: false,
                    onChanged: (value) => formNotifer.updateName(value),
                    keyboardType: TextInputType.text,
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.person_outline, size: 20),
                      labelText: "Enter your name",
                      errorText: formState.nameError,
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    autocorrect: false,
                    onChanged: (value) => formNotifer.updateEmail(value),
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.mail_outline, size: 20),
                      labelText: "Enter your email",
                      errorText: formState.emailError,
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    autocorrect: false,
                    onChanged: (value) => formNotifer.updatePassword(value),
                    keyboardType: TextInputType.visiblePassword,
                    obscureText: formState.isPasswordHidden,
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.lock_outline, size: 20),
                      labelText: "Enter your password",
                      errorText: formState.passwordError,
                      suffixIcon: IconButton(
                        onPressed: () => formNotifer.togglePasswordVisibility(),
                        icon: Icon(
                          formState.isPasswordHidden
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                          size: 20,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 22),
                  formState.isLoading
                      ? const Center(child: CircularProgressIndicator())
                      : MyButton(
                          onTab: formState.isFormValid ? sigup : null,
                          buttonText: "Sign Up",
                        ),
                  const SizedBox(height: 22),
                  Row(
                    children: [
                      Expanded(child: Divider(color: palette.line)),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Text(
                          'or',
                          style: TextStyle(fontSize: 12, color: palette.muted),
                        ),
                      ),
                      Expanded(child: Divider(color: palette.line)),
                    ],
                  ),
                  const SizedBox(height: 18),
                  // for google auth
                  const GoogleLoginScreen(),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        'Already have an account? ',
                        style: TextStyle(fontSize: 13, color: palette.muted),
                      ),
                      GestureDetector(
                        onTap: () {
                          NavigationHelper.push(context, const UserLoginScreen());
                        },
                        child: Text(
                          'Login',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: context.colors.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Center(child: TermsOfUse()),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
