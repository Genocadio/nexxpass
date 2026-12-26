package com.nexxserve.nexxpass.transfer

import android.app.Activity
import com.nexxserve.nexxpass.PlatformSecurityHelper
import android.graphics.BitmapFactory
import android.util.Log
import androidx.credentials.CredentialManagerCallback
import androidx.credentials.providerevents.ProviderEventsManager
import androidx.credentials.providerevents.exception.ImportCredentialsCancellationException
import androidx.credentials.providerevents.exception.ImportCredentialsException
import androidx.credentials.providerevents.exception.ImportCredentialsNoExportOptionException
import androidx.credentials.providerevents.exception.RegisterExportException
import androidx.credentials.providerevents.transfer.CredentialTypes
import androidx.credentials.providerevents.transfer.ExportEntry
import androidx.credentials.providerevents.transfer.ImportCredentialsRequest
import androidx.credentials.providerevents.transfer.KnownExtensions
import androidx.credentials.providerevents.transfer.ProviderImportCredentialsResponse
import androidx.credentials.providerevents.transfer.RegisterExportRequest
import androidx.credentials.providerevents.transfer.RegisterExportResponse
import com.nexxserve.nexxpass.R
import com.nexxserve.nexxpass.transfer.ExportRegistry
import io.flutter.plugin.common.MethodChannel

/**
 * The Credentials Transfer API (CXP/CXF) for the `com.nexxserve.nexxpass/platform`
 * channel: registers NexxPass as an export source and runs the system
 * selector to import a CXF document from a peer provider.
 * See docs/credential-transfer.md.
 */
internal class CredentialTransferBridge(
    private val activity: Activity,
    private val security: PlatformSecurityHelper,
) {
    private companion object {
        // Same tag as before the split, so log filters keep matching.
        const val TAG = "NexxPass.MainActivity"
    }

    /**
     * Credential types NexxPass both exports and imports through the
     * Credentials Transfer API — the v1 CXF surface implemented in
     * `rust/src/vault/cxf.rs`. Kept identical on both sides so our own
     * import→export round trip never asks a peer for a type we refuse to
     * receive (or vice versa).
     */
    private val transferCredentialTypes = setOf(
        CredentialTypes.CREDENTIAL_TYPE_BASIC_AUTH,
        CredentialTypes.CREDENTIAL_TYPE_PUBLIC_KEY,
        CredentialTypes.CREDENTIAL_TYPE_TOTP,
        CredentialTypes.CREDENTIAL_TYPE_NOTE,
        CredentialTypes.CREDENTIAL_TYPE_CREDIT_CARD,
        CredentialTypes.CREDENTIAL_TYPE_ADDRESS,
        CredentialTypes.CREDENTIAL_TYPE_PERSON_NAME,
        CredentialTypes.CREDENTIAL_TYPE_IDENTITY_DOCUMENT,
        CredentialTypes.CREDENTIAL_TYPE_PASSPORT,
        CredentialTypes.CREDENTIAL_TYPE_DRIVERS_LICENSE,
    )

    /**
     * Registers NexxPass with the system as a credential-transfer *export*
     * source, so other password managers can offer us as a place to import
     * from. Best-effort: on OS tiers where the transfer framework is
     * unavailable, registration is refused and our entry simply never
     * appears — nothing else in the app depends on it. Re-running at app
     * start refreshes the metadata and overrides prior entries.
     */
    fun registerCredentialExport() {
        val appContext = activity.applicationContext
        val accountDisplayName = activity.getString(R.string.cxp_account_display_name)
        val userDisplayName = activity.getString(R.string.cxp_user_display_name)
        security.cryptoExecutor.execute {
            try {
                if (!ExportRegistry.isAvailable(appContext)) {
                    Log.w(TAG, "credential export registration skipped: no secure nonce storage")
                    return@execute
                }
                // Rotate the entry nonce on every registration; it is persisted
                // only once the system accepted the entry, so the stored value
                // and the value the selector holds always agree.
                val entryId = ExportRegistry.newEntryId()
                val icon = BitmapFactory.decodeResource(appContext.resources, R.mipmap.ic_launcher)
                val entry = ExportEntry(
                    entryId,
                    accountDisplayName,
                    userDisplayName,
                    icon,
                    transferCredentialTypes,
                )
                // `create()` bundles the default WASM matcher from library
                // assets, which intersects the peer's requested types with ours.
                val request = RegisterExportRequest.create(appContext, listOf(entry))
                ProviderEventsManager.create(appContext).registerExportAsync(
                    request,
                    security.cryptoExecutor,
                    object : CredentialManagerCallback<RegisterExportResponse, RegisterExportException> {
                        override fun onResult(result: RegisterExportResponse) {
                            val persisted =
                                ExportRegistry.persistEntryId(appContext, entryId)
                            Log.i(
                                TAG,
                                "credential export registered" +
                                    if (persisted) "" else " (nonce persist failed)",
                            )
                        }

                        override fun onError(e: RegisterExportException) {
                            // Typically RegisterExportProviderConfigurationException
                            // on OS tiers without the transfer framework. The old
                            // nonce stays persisted, matching what the system
                            // still holds from the previous registration.
                            Log.w(TAG, "export registration refused: ${e.javaClass.simpleName}")
                        }
                    },
                )
            } catch (e: Throwable) {
                Log.w(TAG, "credential export registration unavailable", e)
            }
        }
    }

    /**
     * Runs the system-mediated transfer *into* NexxPass: the selector lists
     * every installed provider with a registered export entry, and the
     * chosen one hands back a FIDO CXF document. Completes the Dart future
     * with the CXF JSON string, `null` when the user dismisses the
     * selector, or a coded error otherwise.
     */
    fun startCredentialTransferImport(channelResult: MethodChannel.Result) {
        try {
            val manager = ProviderEventsManager.create(activity)
            val request = ImportCredentialsRequest(
                transferCredentialTypes,
                setOf(KnownExtensions.KNOWN_EXTENSION_SHARED),
            )
            manager.importCredentialsAsync(
                activity,
                request,
                null,
                security.cryptoExecutor,
                object :
                    CredentialManagerCallback<ProviderImportCredentialsResponse, ImportCredentialsException> {
                    override fun onResult(result: ProviderImportCredentialsResponse) {
                        // The response wraps the exporter's CXF document; the
                        // exporter's identity rides along for provenance but
                        // the Rust parser never trusts it (it reads
                        // `exporterRpId` from the document itself).
                        val cxf = result.response.responseJson
                        if (cxf.length > 50 * 1024 * 1024) {
                            security.mainHandler.post {
                                channelResult.error(
                                    "payload_too_large",
                                    "Transferred credential file exceeds 50 MB limit.",
                                    null,
                                )
                            }
                            return
                        }
                        security.mainHandler.post { channelResult.success(cxf) }
                    }

                    override fun onError(e: ImportCredentialsException) {
                        security.mainHandler.post {
                            when (e) {
                                // Dismissed selector — not an error.
                                is ImportCredentialsCancellationException ->
                                    channelResult.success(null)
                                is ImportCredentialsNoExportOptionException ->
                                    channelResult.error(
                                        "no_exporter",
                                        "No other password manager offered an export.",
                                        null,
                                    )
                                else -> channelResult.error(
                                    "import_failed",
                                    e.message ?: "Credential transfer failed.",
                                    e.javaClass.simpleName,
                                )
                            }
                        }
                    }
                },
            )
        } catch (e: Throwable) {
            Log.w(TAG, "credential transfer import unavailable", e)
            channelResult.error("import_unavailable", e.message, e.javaClass.simpleName)
        }
    }
}
