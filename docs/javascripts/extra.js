/* K8s 学习手册 — 交互增强 */
(function () {
  "use strict";

  /* ---------- 阅读进度 ---------- */
  function mountProgress() {
    if (document.querySelector(".reading-progress")) return;
    var bar = document.createElement("div");
    bar.className = "reading-progress";
    document.body.appendChild(bar);

    function update() {
      var doc = document.documentElement;
      var max = doc.scrollHeight - doc.clientHeight;
      var ratio = max > 0 ? doc.scrollTop / max : 0;
      bar.style.transform = "scaleX(" + Math.min(1, Math.max(0, ratio)) + ")";
    }

    window.addEventListener("scroll", update, { passive: true });
    window.addEventListener("resize", update);
    update();
  }

  /* ---------- 快捷键：/ 聚焦搜索 ---------- */
  function mountSearchShortcut() {
    document.addEventListener("keydown", function (event) {
      if (event.key !== "/" || event.metaKey || event.ctrlKey || event.altKey) return;
      var tag = (event.target.tagName || "").toLowerCase();
      if (tag === "input" || tag === "textarea" || event.target.isContentEditable) return;
      var input = document.querySelector(".md-search__input");
      if (!input) return;
      event.preventDefault();
      input.focus();
    });
  }

  /* ---------- 外链新窗口 ---------- */
  function mountExternalLinks() {
    var links = document.querySelectorAll('.md-content a[href^="http"]');
    links.forEach(function (link) {
      try {
        if (new URL(link.href).hostname !== window.location.hostname) {
          link.target = "_blank";
          link.rel = "noopener noreferrer";
        }
      } catch (e) {
        /* ignore */
      }
    });
  }

  function boot() {
    mountProgress();
    mountSearchShortcut();
    mountExternalLinks();
  }

  if (typeof document$ !== "undefined" && document$.subscribe) {
    document$.subscribe(mountExternalLinks);
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", boot);
  } else {
    boot();
  }
})();
