/// Two handshakes between ordinary screens and the auto-lock policy.
///
/// These are plain holders rather than providers **on purpose**, and the
/// reason is worth writing down: both sides have to write them from
/// `initState` and `dispose`, which is exactly where Riverpod forbids a
/// provider write. `ProviderScope` inflates the entire app inside its own
/// first build, so a write from a widget lifecycle marks the scope dirty
/// mid-build and trips Flutter's `!_dirty` assertion.
///
/// Nothing ever watches these either. The only readers are event handlers and
/// the auto-lock timer, both of which need the answer once and do not care
/// about notifications — so a provider would have added no capability, only
/// that restriction.
library;

/// The mounted editor's live "do I hold unsaved work?" query, or `null` when
/// no screen does.
///
/// The foreground inactivity lock consults this when its window expires and
/// re-arms instead of locking: the form exists only in widget memory, and the
/// lock's redirect to `/unlock` unmounts the editor, discarding every
/// keystroke without a word. A half-written entry is worth more than a few
/// extra unlocked seconds while its author is still in front of the screen.
///
/// Deliberately a *query* rather than a flag a screen updates on each edit.
/// The caller of a query gets the right answer even for the edits that never
/// route through a keystroke listener — picking a folder, adding a URI row,
/// switching kind. A flag would silently miss every setter that forgot to
/// report in.
///
/// The *background* lock ignores it on purpose. Leaving the app is an
/// explicit act, and holding the vault decrypted behind another app is a
/// worse outcome than losing the entry — Android's own screen timeout already
/// bounds how long a foreground session can sit there.
bool Function()? unsavedEditsQuery;

/// What the auto-lock observer restarts the inactivity window with, or `null`
/// once the observer is gone.
///
/// Soft-keyboard keystrokes are delivered to the IME's own window, not to
/// this process, so typing on its own leaves the inactivity clock running.
/// Screens call this as the user types; the observer publishes itself here
/// for as long as it is alive, and takes itself back in `dispose` so a stale
/// hook can never re-arm a timer nobody will cancel.
void Function()? noteUserInteraction;
