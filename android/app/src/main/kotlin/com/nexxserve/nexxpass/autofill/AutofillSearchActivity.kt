package com.nexxserve.nexxpass.autofill

import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import android.app.assist.AssistStructure
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.service.autofill.Dataset
import android.text.Editable
import android.text.TextWatcher
import android.util.Log
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.autofill.AutofillId
import android.view.autofill.AutofillManager
import android.widget.BaseAdapter
import android.widget.EditText
import android.widget.ImageButton
import android.widget.ListView
import android.widget.ProgressBar
import android.widget.TextView
import com.nexxserve.nexxpass.R
import io.flutter.embedding.engine.FlutterEngine
import java.util.concurrent.ExecutorService

/**
 * Vault search shown from the autofill popup's "Search NexxPass" row.
 *
 * The Android framework cannot build datasets lazily, so a fill response can
 * never offer "pick anything from the vault" without decrypting every
 * candidate password up front. The response therefore carries this activity as
 * its authentication IntentSender: the user picks a record here, and the
 * resulting [Dataset] is returned to the framework through
 * [AutofillManager.EXTRA_AUTHENTICATION_RESULT] — the same in-place flow
 * Bitwarden uses for its "My vault" row.
 *
 * The activity is exported because the framework reaches it through the
 * PendingIntent. A one-time [AutofillLaunchGuard] token rejects forged launches
 * before any vault data is shown; the intent itself carries no credential, and
 * the returned dataset only contains values for the fields of the form the
 * user was filling.
 */
class AutofillSearchActivity : AppCompatActivity() {

    companion object {
        private const val TAG = "AutofillSearch"
        private const val KEY_VALIDATED = "com.nexxserve.nexxpass.KEY_VALIDATED"

        /**
         * Set when the picker was opened by the accessibility fallback rather
         * than by an autofill fill response.
         *
         * The two paths differ in how a value is delivered: an autofill pick
         * hands a [Dataset] back to the framework, while an accessibility pick
         * writes into the fields itself, because there is no structure for the
         * framework to apply anything to.
         */
        const val EXTRA_ACCESSIBILITY_PICK = "com.nexxserve.nexxpass.ACCESSIBILITY_PICK"
        const val EXTRA_ACCESSIBILITY_FORM = "com.nexxserve.nexxpass.ACCESSIBILITY_FORM"
        const val EXTRA_ACCESSIBILITY_PACKAGE = "com.nexxserve.nexxpass.ACCESSIBILITY_PACKAGE"
        const val EXTRA_ACCESSIBILITY_TOKEN = "com.nexxserve.nexxpass.ACCESSIBILITY_TOKEN"

        /**
         * True when this launch carries the accessibility service's nonce, which
         * only a process that has the service running can produce.
         */
        private fun isTrustedAccessibilityLaunch(intent: Intent): Boolean {
            val token = intent.getStringExtra(EXTRA_ACCESSIBILITY_TOKEN)
            return token != null && token == AccessibilityAutofillService.currentToken()
        }
    }

    private val executor: ExecutorService = AutofillWorker.newExecutor("nexxpass-autofill-search")
    private val mainHandler = Handler(Looper.getMainLooper())

    private lateinit var subtitleView: TextView
    private lateinit var filterInput: EditText
    private lateinit var clearButton: ImageButton
    private lateinit var listView: ListView
    private lateinit var loadingView: ProgressBar
    private lateinit var emptyView: TextView
    private val searchAdapter = SearchAdapter()

    private var allRecords: List<Map<String, String>> = emptyList()
    private var engine: FlutterEngine? = null
    private var usernameIds: List<AutofillId> = emptyList()
    private var passwordIds: List<AutofillId> = emptyList()
    private var cardTargets: Map<AutofillId, NexxPassAutofillService.Companion.CardTarget>? = null
    private var identityTargets: Map<AutofillId, NexxPassAutofillService.Companion.IdentityTarget>? = null
    private var formKind: String = "login"
    private var searchDomain: String = ""

    /** The pin a pick adds when "Use in this app" is ticked; "" when not offered. */
    private var rememberPin: String = ""
    private var rememberBox: android.widget.CheckBox? = null
    private var lockedDialog: AlertDialog? = null
    private var isFilling: Boolean = false

    /** The form the accessibility service detected, when this is an a11y pick. */
    private var accessibilityForm: AccessibilityForm? = null
    private val accessibilityPick: Boolean
        get() = intent.getBooleanExtra(EXTRA_ACCESSIBILITY_PICK, false)

    private var sessionAcquired = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        AutofillSession.acquire()
        sessionAcquired = true

        // The a11y path is launched by our own notification, not by the
        // framework, so there is no launch token to check — but the activity is
        // exported, and an exported activity that lists the vault must still
        // refuse a launch that did not come from the service.
        val wasValidated = savedInstanceState?.getBoolean(KEY_VALIDATED, false) == true
        if (accessibilityPick) {
            if (!isTrustedAccessibilityLaunch(intent)) {
                Log.w(TAG, "Rejected accessibility pick: launch did not come from the service")
                finishCanceled()
                return
            }
        } else if (!wasValidated &&
            !AutofillLaunchGuard.consume(intent.getStringExtra(AutofillLaunchGuard.EXTRA_TOKEN))
        ) {
            Log.w(TAG, "Rejected launch: missing or invalid launch token")
            finishCanceled()
            return
        }

        // The list reveals which services the user holds accounts with.
        window.setFlags(
            WindowManager.LayoutParams.FLAG_SECURE,
            WindowManager.LayoutParams.FLAG_SECURE
        )
        window.decorView.filterTouchesWhenObscured = true
        setContentView(R.layout.autofill_search_activity)

        subtitleView = findViewById(R.id.autofill_search_subtitle)
        filterInput = findViewById(R.id.autofill_search_filter)
        clearButton = findViewById(R.id.autofill_search_clear)
        listView = findViewById(R.id.autofill_search_list)
        loadingView = findViewById(R.id.autofill_search_loading)
        emptyView = findViewById(R.id.autofill_search_empty)

        findViewById<ImageButton>(R.id.autofill_search_close).setOnClickListener {
            finishCanceled()
        }
        clearButton.setOnClickListener {
            filterInput.text?.clear()
        }
        listView.adapter = searchAdapter

        val domain = intent.getStringExtra(NexxPassAutofillService.EXTRA_SEARCH_DOMAIN).orEmpty()
        searchDomain = domain
        val noun = if (accessibilityPick) {
            intent.getStringExtra(EXTRA_ACCESSIBILITY_FORM)
        } else {
            intent.getStringExtra(NexxPassAutofillService.EXTRA_SEARCH_FORM_KIND)
        }?.takeIf { it == "card" || it == "identity" } ?: "login"
        subtitleView.text = when {
            domain.isNotEmpty() && noun == "card" -> "Pay at $domain"
            domain.isNotEmpty() && noun == "identity" -> "Fill details for $domain"
            domain.isNotEmpty() -> "Sign in to $domain"
            noun == "card" -> "Pick a saved card"
            noun == "identity" -> "Pick saved details"
            else -> "Pick a saved login"
        }

        // Which app these suggestions are being matched against. The subtitle
        // above can only ever answer "where on the web?" — for a native form
        // it says nothing at all — so the source app is named separately, and
        // with its own package rather than a label guessed from it.
        val sourcePackage = if (accessibilityPick) {
            intent.getStringExtra(EXTRA_ACCESSIBILITY_PACKAGE).orEmpty()
        } else {
            intent.getStringExtra(NexxPassAutofillService.EXTRA_SEARCH_PACKAGE).orEmpty()
        }
        val sourceIdentity = AppIdentity.resolve(this, sourcePackage)
        findViewById<View>(R.id.autofill_app_identity).bindAppIdentity(sourceIdentity)

        // A login picked by hand for an app can be tied to that app, so the
        // next time it is suggested straight away (and only to this app,
        // signed as it is now). Not for a site: a browser is not the account.
        if (noun == "login" && domain.isEmpty()) {
            val app = AutofillMatchTarget.packageFor(
                "", sourcePackage, AutofillMatchTarget.isBrowserPackage(this, sourcePackage)
            )
            rememberPin = AutofillMatchTarget.pinFacet(this, app)
            if (rememberPin.isNotEmpty()) {
                rememberBox = findViewById<android.widget.CheckBox>(R.id.autofill_search_remember).apply {
                    text = "Use in ${sourceIdentity?.label ?: app} from now on"
                    visibility = View.VISIBLE
                }
            }
        }

        // Match the infinite-scrolling list's top padding to the actual
        // floating header height so the first card starts cleanly below it
        // whether the centered app/web source pill is shown or hidden.
        val headerView = findViewById<View>(R.id.autofill_search_header)
        headerView.addOnLayoutChangeListener { v, _, _, _, _, _, _, _, _ ->
            val topPad = v.height + (4 * resources.displayMetrics.density).toInt()
            if (listView.paddingTop != topPad) {
                listView.setPadding(
                    listView.paddingLeft,
                    topPad,
                    listView.paddingRight,
                    listView.paddingBottom
                )
            }
        }

        if (accessibilityPick) {
            // The fields come from the service's last detection, not from an
            // AssistStructure, so there is nothing to parse here. A form that
            // has since been dismissed is not fillable and the pick is refused
            // rather than applied to whatever happens to be on screen.
            val form = AccessibilityFormQueue.peek()
            if (form == null || form.formKind != noun) {
                Log.w(TAG, "No pending accessibility form for this pick")
                finishCanceled()
                return
            }
            accessibilityForm = form
            formKind = noun
        } else run {
            val structure = readAssistStructure()
            // Which kind of form the user came from decides both the fields to
            // fill and the records to list, so a payment form's search screen
            // shows cards and a login form's shows logins — never a mix.
            formKind = intent.getStringExtra(NexxPassAutofillService.EXTRA_SEARCH_FORM_KIND)
                ?.takeIf { it == "card" || it == "identity" } ?: "login"

            val form = structure?.let { NexxPassAutofillService.parseForm(it) }
            cardTargets = (form as? NexxPassAutofillService.Companion.ParsedForm.Card)?.parsed?.targets
            identityTargets =
                (form as? NexxPassAutofillService.Companion.ParsedForm.Identity)?.parsed?.targets
            val login = (form as? NexxPassAutofillService.Companion.ParsedForm.Login)?.parsed
            if (login != null) {
                usernameIds = login.usernameIds
                passwordIds = login.passwordIds
            }

            val cardFields = cardTargets.orEmpty().keys
            if (formKind == "card" && cardFields.isEmpty()) {
                Log.w(TAG, "No fillable card fields in the search request")
                finishCanceled()
                return
            }
            if (formKind == "identity" && identityTargets.isNullOrEmpty()) {
                Log.w(TAG, "No fillable identity fields in the search request")
                finishCanceled()
                return
            }
            if (formKind == "login" && usernameIds.isEmpty() && passwordIds.isEmpty()) {
                Log.w(TAG, "No fillable login fields in the search request")
                finishCanceled()
                return
            }
        }

        filterInput.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
            override fun afterTextChanged(s: Editable?) {
                clearButton.visibility = if (s.isNullOrEmpty()) View.GONE else View.VISIBLE
                applyFilter()
            }
        })
        listView.setOnItemClickListener { parent, _, position, _ ->
            if (isFilling) return@setOnItemClickListener
            @Suppress("UNCHECKED_CAST")
            val record = parent.adapter.getItem(position) as? Map<String, String> ?: return@setOnItemClickListener
            fillWith(record)
        }

        loadRecords()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(KEY_VALIDATED, true)
    }

    override fun onDestroy() {
        lockedDialog?.dismiss()
        lockedDialog = null
        if (sessionAcquired) {
            AutofillSession.release()
            sessionAcquired = false
        }
        executor.shutdownNow()
        super.onDestroy()
    }

    private fun readAssistStructure(): AssistStructure? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(AutofillManager.EXTRA_ASSIST_STRUCTURE, AssistStructure::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(AutofillManager.EXTRA_ASSIST_STRUCTURE)
        }

    private fun loadRecords() {
        subtitleView.text = "Loading vault…"
        loadingView.visibility = View.VISIBLE
        emptyView.visibility = View.GONE
        executor.execute {
            try {
                val obtained = NexxPassAutofillService.obtainEngine(
                    this,
                    NexxPassAutofillService.UNLOCK_ENGINE_READY_TIMEOUT_MS
                )
                if (obtained == null) {
                    post {
                        loadingView.visibility = View.GONE
                        showNotice("NexxPass is still starting. Try again in a moment.")
                    }
                    return@execute
                }
                engine = obtained
                val unlocked =
                    NexxPassAutofillService.queryBridge(obtained, "isUnlocked", null) as? Boolean
                        ?: false
                if (!unlocked) {
                    post {
                        loadingView.visibility = View.GONE
                        showLocked()
                    }
                    return@execute
                }
                val raw = NexxPassAutofillService.queryBridge(obtained, "listRecords", null)
                // The bridge returns every record; keep only the kind this form
                // accepts so a username is never shown next to a card number.
                val wantedType = when (formKind) {
                    "card" -> "card"
                    "identity" -> "identity"
                    else -> "login"
                }
                val records = decodeRecords(raw)
                    .filter { it["recordType"] == wantedType }
                post {
                    loadingView.visibility = View.GONE
                    allRecords = records
                    val noun = when (formKind) {
                        "card" -> "card"
                        "identity" -> "identity"
                        else -> "login"
                    }
                    subtitleView.text = if (records.isEmpty()) {
                        when (formKind) {
                            "card" -> "No saved cards yet"
                            "identity" -> "No saved identities yet"
                            else -> "No saved logins yet"
                        }
                    } else {
                        "${records.size} saved $noun${if (records.size == 1) "" else "s"}"
                    }
                    applyFilter()
                }
            } catch (e: Exception) {
                // An exception escaping an executor Runnable reaches the
                // default uncaught handler and kills the app process.
                post {
                    loadingView.visibility = View.GONE
                    showNotice("Could not reach the vault. Try again in a moment.")
                }
            }
        }
    }

    private fun fillWith(record: Map<String, String>) {
        val selectedEngine = engine ?: return
        if (isFilling) return
        isFilling = true
        subtitleView.text = "Filling…"
        val appPin = if (rememberBox?.isChecked == true) rememberPin else ""
        executor.execute {
            try {
                val unlocked =
                    NexxPassAutofillService.queryBridge(selectedEngine, "isUnlocked", null) as? Boolean
                        ?: false
                if (!unlocked) {
                    post { showLocked() }
                    return@execute
                }
                if (accessibilityPick) {
                    fillViaAccessibility(selectedEngine, record)
                    return@execute
                }
                val targets = cardTargets
                val identityFields = identityTargets
                val dataset = when {
                    formKind == "card" && targets != null ->
                        NexxPassAutofillService.buildCardDataset(
                            this,
                            inlineSpec = null,
                            engine = selectedEngine,
                            record = record,
                            card = NexxPassAutofillService.Companion.ParsedCard(
                                targets = targets,
                                numberIds = targets.keys.toList(),
                                optionalIds = emptyList(),
                            ),
                        )
                    formKind == "identity" && identityFields != null ->
                        NexxPassAutofillService.buildIdentityDataset(
                            this,
                            inlineSpec = null,
                            engine = selectedEngine,
                            record = record,
                            identity = NexxPassAutofillService.Companion.ParsedIdentity(
                                targets = identityFields,
                                optionalIds = emptyList(),
                            ),
                        )
                    else ->
                        NexxPassAutofillService.buildDataset(
                            this,
                            inlineSpec = null,
                            engine = selectedEngine,
                            record = record,
                            usernameIds = usernameIds,
                            passwordIds = passwordIds
                        )
                }
                // A search pick is a use like any other: noted on this device,
                // and a login's 2FA code copied (see AutofillPickActivity).
                var totp: String? = null
                var clearAfterMs = 0L
                val pickedUuid = record["uuid"]
                if (dataset != null && pickedUuid != null) {
                    try {
                        val reply = NexxPassAutofillService.queryBridge(
                            selectedEngine,
                            "pickedRecord",
                            mapOf(
                                "uuid" to pickedUuid,
                                "domain" to searchDomain,
                                "kind" to formKind,
                                "appPin" to appPin,
                                "appPinAdd" to true,
                            ),
                        ) as? Map<*, *>
                        totp = (reply?.get("totp") as? String)?.takeIf { it.isNotEmpty() }
                        clearAfterMs = (reply?.get("clearAfterMs") as? Number)?.toLong() ?: 0L
                    } catch (_: Exception) {
                        // An extra: the fill goes ahead without it.
                    }
                }
                post {
                    if (dataset == null) {
                        isFilling = false
                        subtitleView.text = when (formKind) {
                            "card" -> "Could not fill that card"
                            "identity" -> "Could not fill those details"
                            else -> "Could not fill that login"
                        }
                        return@post
                    }
                    if (formKind == "login") {
                        // An explicit search pick is the one moment a choice is
                        // known by construction — the framework never reports
                        // which dataset it applied — so it feeds the recency
                        // that ranks this record first next time.
                        record["uuid"]?.let { uuid ->
                            AutofillRecencyStore.noteUsed(this, searchDomain, uuid)
                        }
                    }
                    totp?.let { code ->
                        AutofillClipboard.copySensitive(this, code, clearAfterMs)
                        android.widget.Toast.makeText(
                            applicationContext, "2FA code copied", android.widget.Toast.LENGTH_SHORT
                        ).show()
                    }
                    setResult(
                        RESULT_OK,
                        Intent().putExtra(AutofillManager.EXTRA_AUTHENTICATION_RESULT, dataset)
                    )
                    finish()
                }
            } catch (e: Exception) {
                // Same as loadRecords: an escaping exception here would
                // reach the uncaught handler and kill the app process.
                post {
                    isFilling = false
                    subtitleView.text = when (formKind) {
                        "card" -> "Could not fill that card"
                        "identity" -> "Could not fill those details"
                        else -> "Could not fill that login"
                    }
                }
            }
        }
    }

    /**
     * Fills a record into a form found through the accessibility tree.
     *
     * There is no `Dataset` to return here: the framework is not the one asking,
     * so it has no structure to apply anything to. The values are fetched the
     * same lazy way — one bridge call for the whole record, only after the user
     * has picked it — and then written into the fields directly.
     */
    private fun fillViaAccessibility(engine: FlutterEngine, record: Map<String, String>) {
        val uuid = record["uuid"] ?: return
        val values: Map<String, String> = if (formKind == "card") {
            val card = NexxPassAutofillService.fetchCard(engine, uuid) ?: return
            // A combined `MMYY` is what a single expiry field wants; the split
            // values are what separate month/year fields want. Only non-empty
            // ones are offered, so a card with no code leaves that field alone.
            val month = card.digits("expiryMonth")
            val year = card.digits("expiryYear")
            mapOf(
                "cardNumber" to card.digits("number"),
                "cardholderName" to card.text("cardholderName"),
                "expDate" to month + year,
                "expMonth" to month,
                "expYear" to year,
                "cardCode" to card.digits("code"),
            ).filterValues { it.isNotEmpty() }
        } else {
            val password = NexxPassAutofillService.fetchPassword(engine, uuid) ?: return
            val filled = mutableMapOf<String, String>()
            record["username"]?.takeIf { it.isNotEmpty() }?.let { filled["username"] = it }
            if (password.isNotEmpty()) filled["password"] = password
            filled
        }
        post {
            if (values.isNullOrEmpty()) {
                subtitleView.text = "Could not fill that ${if (formKind == "card") "card" else "login"}"
                return@post
            }
            val service = AccessibilityAutofillService.current()
            if (service == null) {
                subtitleView.text = "Turn on the NexxPass accessibility service to fill"
                return@post
            }
            // Node actions must be issued on the main thread, which is where
            // `post` already runs.
            val result = AccessibilityFillApplier.fill(service) { target -> values[target] }
            AccessibilityFormQueue.clear()
            if (result.filled.isEmpty()) {
                subtitleView.text = "That form is no longer on screen"
                return@post
            }
            // A partially applied form is not a failure worth hiding: the fields
            // that were filled stay filled and the user is told what was not.
            if (!result.complete) {
                subtitleView.text = "Filled ${result.filled.size} of " +
                    "${result.filled.size + result.failed.size} fields"
            }
            setResult(RESULT_OK)
            finish()
        }
    }

    private fun applyFilter() {
        val query = filterInput.text?.toString()?.trim()?.lowercase().orEmpty()
        val filtered = if (query.isEmpty()) {
            allRecords
        } else {
            allRecords.filter { record ->
                (record["title"] ?: "").lowercase().contains(query) ||
                    (record["username"] ?: "").lowercase().contains(query) ||
                    (record["cardBrand"] ?: "").lowercase().contains(query)
            }
        }
        searchAdapter.updateRows(filtered)
        when {
            allRecords.isEmpty() -> {
                emptyView.text = when (formKind) {
                    "card" -> "No saved cards yet"
                    "identity" -> "No saved identities yet"
                    else -> "No saved logins yet"
                }
                emptyView.visibility = View.VISIBLE
            }
            filtered.isEmpty() -> {
                emptyView.text = when (formKind) {
                    "card" -> "No matching cards"
                    "identity" -> "No matching identities"
                    else -> "No matching logins"
                }
                emptyView.visibility = View.VISIBLE
            }
            else -> emptyView.visibility = View.GONE
        }
    }

    private fun showLocked() {
        if (isFinishing || isDestroyed) return
        lockedDialog = AlertDialog.Builder(this, R.style.Theme_NexxPass_UnlockDialog)
            .setTitle("NexxPass is locked")
            .setMessage("Unlock NexxPass, then choose Search NexxPass again.")
            .setCancelable(false)
            .setPositiveButton("OK") { _, _ -> finishCanceled() }
            .create()
        lockedDialog?.show()
    }

    private fun showNotice(message: String) {
        if (isFinishing || isDestroyed) return
        subtitleView.text = message
    }

    /** A value from a bridge map, or "" when it is absent or not a string. */
    private fun Map<String, Any?>.text(key: String): String = (this[key] as? String).orEmpty()

    /**
     * A numeric value from a bridge map with the separators removed.
     *
     * The same treatment the dataset builder applies: a card number arriving
     * with spaces or dashes still has to be typed into a field that validates
     * digits, and an expiry is read as one value whether it was stored as a
     * number or a zero-padded string.
     */
    private fun Map<String, Any?>.digits(key: String): String {
        val raw = when (val value = this[key]) {
            is String -> value
            is Number -> value.toString()
            else -> ""
        }
        return raw.filter { it.isDigit() }
    }

    private fun finishCanceled() {        setResult(RESULT_CANCELED)
        finish()
    }

    private fun post(block: () -> Unit) {
        mainHandler.post {
            if (!isFinishing && !isDestroyed) {
                block()
            }
        }
    }

    private fun decodeRecords(raw: Any?): List<Map<String, String>> {
        if (raw !is Map<*, *>) return emptyList()
        val list = raw["records"] as? List<*> ?: return emptyList()
        return list
            .filterIsInstance<Map<*, *>>()
            .map { entry ->
                mapOf(
                    "uuid" to (entry["uuid"] as? String ?: ""),
                    "title" to (entry["title"] as? String ?: ""),
                    "username" to (entry["username"] as? String ?: ""),
                    "recordType" to (entry["recordType"] as? String ?: "login"),
                    "cardBrand" to (entry["cardBrand"] as? String ?: ""),
                )
            }
            .filter { (it["uuid"] ?: "").isNotEmpty() }
    }

    /**
     * Two-line list row: title, then username. `simple_list_item_2` keeps the
     * whole screen visually native without extra resources.
     */
    private inner class SearchAdapter : BaseAdapter() {
        private var rows: List<Map<String, String>> = emptyList()

        fun updateRows(next: List<Map<String, String>>) {
            rows = next
            notifyDataSetChanged()
        }

        override fun getCount(): Int = rows.size

        override fun getItem(position: Int): Any = rows[position]

        override fun getItemId(position: Int): Long = rows[position]["uuid"].hashCode().toLong()

        override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
            val view = convertView ?: layoutInflater.inflate(
                R.layout.autofill_search_row, parent, false
            )
            val record = rows[position]
            val title = record["title"].orEmpty().ifEmpty { "NexxPass" }
            val avatarView = view.findViewById<TextView>(R.id.autofill_row_avatar)
            val text1 = view.findViewById<TextView>(R.id.autofill_row_title)
            val text2 = view.findViewById<TextView>(R.id.autofill_row_subtitle)

            avatarView.text = title.trim().take(1).uppercase().ifEmpty { "•" }
            text1.text = title
            // Cards have no username; the brand is what identifies one.
            text2.text = when (formKind) {
                "card" -> record["cardBrand"].orEmpty().ifEmpty { "Saved card" }
                "identity" -> record["title"].orEmpty().ifEmpty { "Saved identity" }
                else -> record["username"].orEmpty().ifEmpty { "Saved login" }
            }
            return view
        }
    }
}
