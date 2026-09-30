package com.nexxserve.nexxpass.autofill

import android.app.Activity
import android.app.AlertDialog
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
import android.widget.ListView
import android.widget.TextView
import com.nexxserve.nexxpass.R
import io.flutter.embedding.engine.FlutterEngine
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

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
class AutofillSearchActivity : Activity() {

    companion object {
        private const val TAG = "AutofillSearch"
    }

    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    private lateinit var subtitleView: TextView
    private lateinit var filterInput: EditText
    private lateinit var listView: ListView
    private lateinit var emptyView: TextView

    private var allRecords: List<Map<String, String>> = emptyList()
    private var engine: FlutterEngine? = null
    private var usernameIds: List<AutofillId> = emptyList()
    private var passwordIds: List<AutofillId> = emptyList()
    private var lockedDialog: AlertDialog? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        if (savedInstanceState == null &&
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
        setContentView(R.layout.autofill_search_activity)

        subtitleView = findViewById(R.id.autofill_search_subtitle)
        filterInput = findViewById(R.id.autofill_search_filter)
        listView = findViewById(R.id.autofill_search_list)
        emptyView = findViewById(R.id.autofill_search_empty)

        val domain = intent.getStringExtra(NexxPassAutofillService.EXTRA_SEARCH_DOMAIN).orEmpty()
        subtitleView.text =
            if (domain.isNotEmpty()) "Sign in to $domain" else "Pick a saved login"

        val structure = readAssistStructure()
        val login = structure?.let { NexxPassAutofillService.parseLogin(it) }
        usernameIds = login?.usernameIds.orEmpty()
        passwordIds = login?.passwordIds.orEmpty()
        if (usernameIds.isEmpty() && passwordIds.isEmpty()) {
            Log.w(TAG, "No fillable login fields in the search request")
            finishCanceled()
            return
        }

        filterInput.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
            override fun afterTextChanged(s: Editable?) = applyFilter()
        })
        listView.setOnItemClickListener { parent, _, position, _ ->
            @Suppress("UNCHECKED_CAST")
            val record = parent.adapter.getItem(position) as? Map<String, String> ?: return@setOnItemClickListener
            fillWith(record)
        }

        loadRecords()
    }

    override fun onDestroy() {
        lockedDialog?.dismiss()
        lockedDialog = null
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
        executor.execute {
            val obtained = NexxPassAutofillService.obtainEngine(
                this,
                NexxPassAutofillService.UNLOCK_ENGINE_READY_TIMEOUT_MS
            )
            if (obtained == null) {
                post { showNotice("NexxPass is still starting. Try again in a moment.") }
                return@execute
            }
            engine = obtained
            val unlocked =
                NexxPassAutofillService.queryBridge(obtained, "isUnlocked", null) as? Boolean
                    ?: false
            if (!unlocked) {
                post { showLocked() }
                return@execute
            }
            val raw = NexxPassAutofillService.queryBridge(obtained, "listRecords", null)
            val records = decodeRecords(raw)
            post {
                allRecords = records
                subtitleView.text = if (records.isEmpty()) {
                    "No saved logins yet"
                } else {
                    "${records.size} saved login${if (records.size == 1) "" else "s"}"
                }
                applyFilter()
            }
        }
    }

    private fun fillWith(record: Map<String, String>) {
        val selectedEngine = engine ?: return
        subtitleView.text = "Filling…"
        executor.execute {
            val unlocked =
                NexxPassAutofillService.queryBridge(selectedEngine, "isUnlocked", null) as? Boolean
                    ?: false
            if (!unlocked) {
                post { showLocked() }
                return@execute
            }
            val dataset = NexxPassAutofillService.buildDataset(
                this,
                inlineSpec = null,
                engine = selectedEngine,
                record = record,
                usernameIds = usernameIds,
                passwordIds = passwordIds
            )
            post {
                if (dataset == null) {
                    subtitleView.text = "Could not fill that login"
                    return@post
                }
                setResult(
                    RESULT_OK,
                    Intent().putExtra(AutofillManager.EXTRA_AUTHENTICATION_RESULT, dataset)
                )
                finish()
            }
        }
    }

    private fun applyFilter() {
        val query = filterInput.text?.toString()?.trim()?.lowercase().orEmpty()
        val filtered = if (query.isEmpty()) {
            allRecords
        } else {
            allRecords.filter { record ->
                (record["title"] ?: "").lowercase().contains(query) ||
                    (record["username"] ?: "").lowercase().contains(query)
            }
        }
        listView.adapter = SearchAdapter(filtered)
        when {
            allRecords.isEmpty() -> {
                emptyView.text = "No saved logins yet"
                emptyView.visibility = View.VISIBLE
            }
            filtered.isEmpty() -> {
                emptyView.text = "No matching logins"
                emptyView.visibility = View.VISIBLE
            }
            else -> emptyView.visibility = View.GONE
        }
    }

    private fun showLocked() {
        if (isFinishing) return
        lockedDialog = AlertDialog.Builder(this)
            .setTitle("NexxPass is locked")
            .setMessage("Unlock NexxPass, then choose Search NexxPass again.")
            .setCancelable(false)
            .setPositiveButton("OK") { _, _ -> finishCanceled() }
            .create()
        lockedDialog?.show()
    }

    private fun showNotice(message: String) {
        if (isFinishing) return
        subtitleView.text = message
    }

    private fun finishCanceled() {
        setResult(RESULT_CANCELED)
        finish()
    }

    private fun post(block: () -> Unit) {
        mainHandler.post(block)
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
                )
            }
            .filter { (it["uuid"] ?: "").isNotEmpty() }
    }

    /**
     * Two-line list row: title, then username. `simple_list_item_2` keeps the
     * whole screen visually native without extra resources.
     */
    private inner class SearchAdapter(
        private val rows: List<Map<String, String>>
    ) : BaseAdapter() {

        override fun getCount(): Int = rows.size

        override fun getItem(position: Int): Any = rows[position]

        override fun getItemId(position: Int): Long = rows[position]["uuid"].hashCode().toLong()

        override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
            val view = convertView ?: layoutInflater.inflate(
                android.R.layout.simple_list_item_2, parent, false
            )
            val record = rows[position]
            val text1 = view.findViewById<TextView>(android.R.id.text1)
            val text2 = view.findViewById<TextView>(android.R.id.text2)
            text1.text = record["title"].orEmpty().ifEmpty { "NexxPass" }
            text2.text = record["username"].orEmpty().ifEmpty { "Saved login" }
            return view
        }
    }
}
