// Runs before first paint so there is no flash of the wrong theme.
// Keep in sync with src/lib/theme.ts (storage keys and class names).
(function () {
  try {
    var theme = localStorage.getItem('qap-theme') || 'dark';
    var dark = theme === 'dark' || (theme === 'system' && window.matchMedia('(prefers-color-scheme: dark)').matches);
    var root = document.documentElement;
    root.classList.toggle('dark', dark);
    root.style.colorScheme = dark ? 'dark' : 'light';
    root.dataset.density = localStorage.getItem('qap-density') || 'comfortable';
  } catch (e) {
    document.documentElement.classList.add('dark');
  }
})();
