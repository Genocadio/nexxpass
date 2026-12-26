part of 'sync_engine.dart';

/// Attachment upload and download alongside record sync.
extension _SyncAttachments on SyncEngine {
  Future<List<Map<String, dynamic>>> _readAttachmentManifest(
    String recordId,
  ) async {
    final encoded = await rust.syncAttachmentManifestJson(recordId: recordId);
    final decoded = jsonDecode(encoded);
    if (decoded is! List || decoded.length > 100) {
      throw const FormatException('Attachment manifest is invalid.');
    }
    final result = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final value in decoded) {
      if (value is! Map<String, dynamic>) {
        throw const FormatException('Attachment manifest entry is invalid.');
      }
      final attachmentId = value['attachment_id'];
      final aid = value['aid'];
      final size = value['size'];
      final createdAt = value['created_at'];
      if (attachmentId is! String ||
          !_canonicalUuid.hasMatch(attachmentId) ||
          !seen.add(attachmentId) ||
          aid is! num ||
          aid <= 0 ||
          size is! num ||
          size <= 0 ||
          size > _maxSyncedAttachmentBytes ||
          createdAt is! num ||
          value['filename'] is! String ||
          value['mime'] is! String) {
        throw const FormatException('Attachment manifest metadata is invalid.');
      }
      result.add(value);
    }
    return result;
  }

  Future<List<String>> _uploadRecordAttachments(String recordId) async {
    final manifest = await _readAttachmentManifest(recordId);
    final crypto = SyncCrypto.instance;
    final accountId = crypto.accountId;
    final syncKey = crypto.getSyncKey(keyVersion: SyncCrypto.writeKeyVersion);
    final uploadedIds = <String>[];

    // Encrypt sequentially (local SQLite access) and upload in bounded chunks
    // of 2 attachments at a time so peak RAM stays bounded even for records
    // with many large attachments.
    const maxInFlightUploads = 2;
    for (var i = 0; i < manifest.length; i += maxInFlightUploads) {
      final chunkEnd = (i + maxInFlightUploads).clamp(0, manifest.length);
      final preparedChunk = <({String attachmentId, List<int> envelope})>[];
      for (var j = i; j < chunkEnd; j++) {
        final attachment = manifest[j];
        final attachmentId = attachment['attachment_id'] as String;
        final envelope = await rust.syncEncryptAttachment(
          recordId: recordId,
          aid: (attachment['aid'] as num).toInt(),
          attachmentId: attachmentId,
          accountId: accountId,
          keyVersion: SyncCrypto.writeKeyVersion,
          syncKey: syncKey,
        );
        if (envelope.isEmpty ||
            envelope.length > _maxSyncedAttachmentEnvelopeBytes) {
          throw const FormatException('Attachment envelope size is invalid.');
        }
        preparedChunk.add((attachmentId: attachmentId, envelope: envelope));
      }

      await Future.wait(
        preparedChunk.map((item) async {
          final watch = Stopwatch()..start();
          final bytes = item.envelope.length;
          try {
            await _client.putAttachment(
              recordId: recordId,
              attachmentId: item.attachmentId,
              keyVersion: SyncCrypto.writeKeyVersion,
              envelope: item.envelope,
            );
            _attachmentUploadCount++;
            _attachmentBytesUploaded += bytes;
            perfLog(
              'sync.attachment.upload bytes=$bytes elapsed_ms=${watch.elapsedMilliseconds} error_code=none',
            );
          } catch (error) {
            perfLog(
              'sync.attachment.upload bytes=$bytes elapsed_ms=${watch.elapsedMilliseconds} error_code=${error.runtimeType}',
            );
            rethrow;
          }
        }),
      );
      uploadedIds.addAll(preparedChunk.map((item) => item.attachmentId));
    }
    return uploadedIds;
  }

  Future<void> _pullRecordAttachments(
    String recordId,
    List<rust.SyncPullAttachment> rawAttachments,
  ) async {
    if (!_canonicalUuid.hasMatch(recordId)) {
      throw const FormatException('Synced record UUID is invalid.');
    }
    if (rawAttachments.length > 100) {
      throw const FormatException('Synced attachment list is invalid.');
    }

    final crypto = SyncCrypto.instance;
    final keepIds = <String>[];
    var hasLegacyAttachmentIds = false;
    final validated =
        <
          ({
            String attachmentId,
            String filename,
            String mime,
            int size,
            int createdAt,
          })
        >[];
    final seen = <String>{};

    for (final value in rawAttachments) {
      final attachmentId = value.attachmentId;
      if (attachmentId.isEmpty) {
        hasLegacyAttachmentIds = true;
        continue;
      }
      final size = value.size.toInt();
      final createdAt = value.createdAt.toInt();
      if (!_canonicalUuid.hasMatch(attachmentId) ||
          !seen.add(attachmentId) ||
          size <= 0 ||
          size > _maxSyncedAttachmentBytes) {
        throw const FormatException('Synced attachment metadata is invalid.');
      }
      validated.add((
        attachmentId: attachmentId,
        filename: value.filename,
        mime: value.mime,
        size: size,
        createdAt: createdAt,
      ));
    }

    // Download and import in small bounded chunks (2 attachments at a time)
    // so peak memory stays bounded even for records with many large attachments
    // while local SQLite writes remain serialized.
    const maxInFlightAttachments = 2;
    for (var i = 0; i < validated.length; i += maxInFlightAttachments) {
      final chunkEnd = (i + maxInFlightAttachments).clamp(0, validated.length);
      final chunk = validated.sublist(i, chunkEnd);
      final chunkResponses = await Future.wait(
        chunk.map((value) async {
          final watch = Stopwatch()..start();
          try {
            final response = await _client.getAttachment(
              recordId: recordId,
              attachmentId: value.attachmentId,
            );
            final bytes = utf8.encode(response['blob'] as String? ?? '').length;
            _attachmentDownloadCount++;
            _attachmentBytesDownloaded += bytes;
            perfLog(
              'sync.attachment.download bytes=$bytes elapsed_ms=${watch.elapsedMilliseconds} error_code=none',
            );
            return response;
          } catch (error) {
            perfLog(
              'sync.attachment.download elapsed_ms=${watch.elapsedMilliseconds} error_code=${error.runtimeType}',
            );
            rethrow;
          }
        }),
      );

      for (var j = 0; j < chunk.length; j++) {
        final value = chunk[j];
        final response = chunkResponses[j];
        if (response['record_id'] != recordId ||
            response['attachment_id'] != value.attachmentId ||
            response['key_version'] is! num ||
            response['blob'] is! String) {
          throw const FormatException(
            'Attachment download response is invalid.',
          );
        }
        final keyVersion = (response['key_version'] as num).toInt();
        final encodedEnvelope = response['blob'] as String;
        final envelope = SyncCrypto.decodeBase64Url(encodedEnvelope);
        if (keyVersion <= 0 ||
            SyncCrypto.base64UrlNoPad(envelope) != encodedEnvelope ||
            envelope.length < 41 ||
            envelope.length > _maxSyncedAttachmentEnvelopeBytes) {
          throw const FormatException(
            'Downloaded attachment envelope is invalid.',
          );
        }
        await rust.syncImportAttachment(
          recordId: recordId,
          attachmentId: value.attachmentId,
          accountId: crypto.accountId,
          keyVersion: keyVersion,
          syncKey: crypto.getSyncKey(keyVersion: keyVersion),
          filename: value.filename,
          mime: value.mime,
          size: value.size,
          createdAt: value.createdAt,
          envelope: envelope,
        );
        keepIds.add(value.attachmentId);
      }
    }

    if (!hasLegacyAttachmentIds) {
      await rust.syncReconcileAttachments(
        recordId: recordId,
        keepAttachmentIds: keepIds,
      );
    }
  }
}
