(function () {
  function init() {
    var root = document.documentElement;
    var button = document.getElementById('theme-toggle');
    if (!button) return;

    var label = button.querySelector('.theme-toggle-label');

    function apply(theme) {
      if (theme === 'dark') {
        root.setAttribute('data-theme', 'dark');
      } else {
        root.removeAttribute('data-theme');
      }
      var dark = theme === 'dark';
      button.setAttribute('aria-pressed', String(dark));
      button.setAttribute('aria-label', dark ? '切换到浅色模式' : '切换到深色模式');
      if (label) label.textContent = dark ? '浅色' : '深色';
    }

    apply(root.getAttribute('data-theme') === 'dark' ? 'dark' : 'light');

    button.addEventListener('click', function () {
      var next = root.getAttribute('data-theme') === 'dark' ? 'light' : 'dark';
      try {
        localStorage.setItem('k8s-theme', next);
      } catch (e) {}
      apply(next);
    });
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
})();
