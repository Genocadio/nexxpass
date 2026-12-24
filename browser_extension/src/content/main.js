/**
 * NexxPass content script: starts the form detector once the page is ready.
 */

// Initialize on page load
if (document.readyState === 'loading') {
  document.addEventListener('DOMContentLoaded', () => {
    const detector = new FormDetector();
    window.formDetector = detector;
    detector.start();
  });
} else {
  const detector = new FormDetector();
  window.formDetector = detector;
  detector.start();
}

// Cleanup on page unload
window.addEventListener('beforeunload', () => {
  if (window.formDetector) {
    window.formDetector.destroy();
  }
});
