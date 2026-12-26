/// The Rust core's bridge API, one generated file per `rust/src/api` module.
///
/// Import this rather than the generated files, so call sites do not depend
/// on how the Rust side is split into modules.
library;

export 'rust/api/attachments.dart';
export 'rust/api/autofill.dart';
export 'rust/api/biometric.dart';
export 'rust/api/device_key.dart';
export 'rust/api/env.dart';
export 'rust/api/export.dart';
export 'rust/api/fido2.dart';
export 'rust/api/folders.dart';
export 'rust/api/import.dart';
export 'rust/api/organization.dart';
export 'rust/api/passwords.dart';
export 'rust/api/records.dart';
export 'rust/api/ssh_agent.dart';
export 'rust/api/sync.dart';
export 'rust/api/sync_attachments.dart';
export 'rust/api/sync_local.dart';
export 'rust/api/sync_merge.dart';
export 'rust/api/sync_pull.dart';
export 'rust/api/trash.dart';
export 'rust/api/types.dart';
export 'rust/api/usage.dart';
export 'rust/api/vault.dart';
