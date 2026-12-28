part of '../../screens/link_account_screen.dart';

// Link account: the verification-code and master-password dialogs.

extension _LinkPasswordDialogs on _LinkAccountScreenState {
  /// The credentials arrived keyed to this pairing's QR secret: the master
  /// password opens them and sets up the vault here.
  Future<void> _showMasterPasswordToJoin({
    required String accountId,
    required List<int> wrapBytes,
    required int keyVersion,
    String? identityPrivateKey,
  }) async {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primaryBlack = isDark ? Colors.white : const Color(0xFF111114);

    final passwordController = TextEditingController();
    var obscure = true;
    String? localError;
    var busy = false;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          Future<void> submitUnlock() async {
            if (busy) return;
            final pwd = passwordController.text;
            if (pwd.isEmpty) {
              setDialogState(() {
                localError = 'Please enter your master password';
              });
              return;
            }

            setDialogState(() {
              busy = true;
              localError = null;
            });

            try {
              final unwrappedKv = await SyncCrypto.instance.unwrapDeviceWrap(
                wrapBytes: wrapBytes,
                keyVersion: keyVersion,
                accountIdOverride: SyncCrypto.decodeBase64Url(accountId),
              );

              await _applyCredentialsAndSync(
                accountId: accountId,
                vaultKey: unwrappedKv,
                keyVersion: keyVersion,
                masterPassword: pwd,
                identityPrivateKey: identityPrivateKey,
              );
              if (ctx.mounted) {
                Navigator.of(ctx).pop();
              }
            } catch (e) {
              setDialogState(() {
                busy = false;
                localError = 'Failed to setup vault: $e';
              });
            }
          }

          return AlertDialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.lg),
            ),
            title: Row(
              children: [
                Icon(
                  Icons.devices_rounded,
                  color: theme.colorScheme.primary,
                  size: 26,
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Device Paired!',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Enter your Master Password to initialize and unlock your synced vault on this device:',
                    style: TextStyle(
                      fontSize: 13,
                      color: primaryBlack.withValues(alpha: 0.7),
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: passwordController,
                    obscureText: obscure,
                    autofocus: true,
                    enabled: !busy,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => submitUnlock(),
                    decoration: InputDecoration(
                      labelText: 'Master Password',
                      prefixIcon: const Icon(Icons.key_rounded, size: 20),
                      suffixIcon: IconButton(
                        icon: Icon(
                          obscure
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 20,
                        ),
                        onPressed: busy
                            ? null
                            : () => setDialogState(() => obscure = !obscure),
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(AppRadius.md),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                    ),
                  ),
                  if (localError != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      localError!,
                      style: TextStyle(
                        color: theme.colorScheme.error,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actionsAlignment: MainAxisAlignment.center,
            actions: [
              TextButton.icon(
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: busy ? null : () => Navigator.of(ctx).pop(),
                label: const Text('Cancel', maxLines: 1, softWrap: false),
              ),
              FilledButton.icon(
                icon: busy
                    ? const FilledButtonSpinner(size: 16)
                    : const Icon(Icons.lock_open_rounded, size: 18),
                onPressed: busy ? null : submitUnlock,
                label: const Text(
                  'Unlock & Sync',
                  maxLines: 1,
                  softWrap: false,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showMasterPasswordDialog({
    required String title,
    required String subtitle,
    required String buttonText,
    required Future<void> Function(String password) onSubmit,
  }) async {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primaryBlack = isDark ? Colors.white : const Color(0xFF111114);

    final controller = TextEditingController();
    var obscure = true;
    String? localError;
    var busy = false;

    await showDialog<void>(
      context: context,
      barrierDismissible: !busy,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.lg),
            ),
            title: Row(
              children: [
                Icon(
                  Icons.lock_outline_rounded,
                  color: theme.colorScheme.primary,
                  size: 26,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(title, style: const TextStyle(fontSize: 18)),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 13,
                      color: primaryBlack.withValues(alpha: 0.7),
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: controller,
                    obscureText: obscure,
                    enabled: !busy,
                    autofocus: true,
                    decoration: InputDecoration(
                      labelText: 'Master Password',
                      prefixIcon: const Icon(Icons.key_rounded, size: 20),
                      suffixIcon: IconButton(
                        icon: Icon(
                          obscure
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 20,
                        ),
                        onPressed: busy
                            ? null
                            : () => setDialogState(() => obscure = !obscure),
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(AppRadius.md),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                    ),
                  ),
                  if (localError != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      localError!,
                      style: TextStyle(
                        color: theme.colorScheme.error,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actionsAlignment: MainAxisAlignment.center,
            actions: [
              TextButton.icon(
                onPressed: busy ? null : () => Navigator.of(ctx).pop(),
                icon: const Icon(Icons.close_rounded, size: 18),
                label: const Text('Cancel', maxLines: 1, softWrap: false),
              ),
              FilledButton.icon(
                onPressed: busy
                    ? null
                    : () async {
                        final pwd = controller.text;
                        if (pwd.isEmpty) {
                          setDialogState(() {
                            localError = 'Please enter your master password';
                          });
                          return;
                        }

                        setDialogState(() {
                          busy = true;
                          localError = null;
                        });

                        try {
                          await onSubmit(pwd);
                          if (ctx.mounted) {
                            Navigator.of(ctx).pop();
                          }
                        } on RecoveryInvalidPasswordException {
                          if (context.mounted) {
                            setDialogState(() {
                              busy = false;
                              localError = 'Incorrect master password. Please verify and try again.';
                            });
                          }
                        } on RecoveryTamperedException catch (e) {
                          if (context.mounted) {
                            setDialogState(() {
                              busy = false;
                              localError = e.message;
                            });
                          }
                        } catch (e) {
                          if (context.mounted) {
                            setDialogState(() {
                              busy = false;
                              localError = 'Failed to restore: $e';
                            });
                          }
                        }
                      },
                icon: busy
                    ? const FilledButtonSpinner(size: 18)
                    : const Icon(Icons.lock_open_rounded, size: 18),
                label: Text(buttonText, maxLines: 1, softWrap: false),
              ),
            ],
          );
        },
      ),
    );
  }
}
