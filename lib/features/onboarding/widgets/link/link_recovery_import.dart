part of '../../screens/link_account_screen.dart';

// Link account: restoring from an account recovery file.

extension _LinkRecoveryImport on _LinkAccountScreenState {
  Future<void> _importRecoveryFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        withData: false,
      );

      if (result == null || result.files.isEmpty) return;

      final file = result.files.first;
      Uint8List? bytes;

      if (file.path != null && file.path!.isNotEmpty) {
        final ioFile = File(file.path!);
        final length = await ioFile.length();
        if (length > AccountRecoveryService.maxRecoveryFileSizeBytes) {
          if (mounted) {
            AppToast.snack(
              context,
              const SnackBar(
                content: Text('File is over 10 MiB'),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
          return;
        }
        bytes = await ioFile.readAsBytes();
      } else if (file.bytes != null) {
        if (file.bytes!.length >
            AccountRecoveryService.maxRecoveryFileSizeBytes) {
          if (mounted) {
            AppToast.snack(
              context,
              const SnackBar(
                content: Text('File is over 10 MiB'),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
          return;
        }
        bytes = file.bytes;
      }

      if (bytes == null || bytes.isEmpty) {
        if (mounted) {
          AppToast.snack(
            context,
            const SnackBar(
              content: Text('Could not read that file'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return;
      }

      await _handleRecoveryBytes(bytes);
    } catch (e) {
      if (mounted) {
        AppToast.snack(
          context,
          SnackBar(
            content: Text('Failed to select file: $e'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _handleRecoveryBytes(
    Uint8List bytes, {
    bool fromQr = false,
  }) async {
    // Basic format check
    final magic = AccountRecoveryService.magicBytes;
    var validMagic = bytes.length >= magic.length;
    if (validMagic) {
      for (var i = 0; i < magic.length; i++) {
        if (bytes[i] != magic[i]) {
          validMagic = false;
          break;
        }
      }
    }

    if (!validMagic) {
      if (mounted) {
        AppToast.snack(
          context,
          const SnackBar(
            content: Text('Not a recovery file (.nxprec)'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    if (!mounted) return;

    await _showMasterPasswordDialog(
      title: fromQr ? 'Decrypt Recovery QR' : 'Decrypt Recovery File',
      subtitle: fromQr
          ? 'Enter the master password used to encrypt this account recovery QR.'
          : 'Enter the master password used to encrypt this account recovery file.',
      buttonText: 'Decrypt & Restore',
      onSubmit: (password) async {
        final recoveryData = await AccountRecoveryService.instance
            .importEncryptedRecovery(
              fileBytes: bytes,
              masterPassword: password,
            );

        await _initializeLocalVault(password);
        await AccountRecoveryService.instance.applyRecoveryData(recoveryData);

        if (mounted) {
          context.go('/initial-sync');
        }
      },
    );
  }

  Future<void> _initializeLocalVault(String masterPassword) async {
    final exists = await VaultService.instance.vaultExists();
    if (!exists) {
      final createBytes = encodeMasterPassword(masterPassword);
      await VaultService.instance.createVault(createBytes);
    }
    final unlockBytes = encodeMasterPassword(masterPassword);
    await VaultService.instance.unlockVault(unlockBytes);

    ref.read(vaultExistsProvider.notifier).state = true;
    ref.read(isUnlockedProvider.notifier).state = true;
  }
}
