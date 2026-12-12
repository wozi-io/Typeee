// Run before first paint on language-neutral links. Explicit locale URLs always win.
(() => {
  const script = document.currentScript;
  const { mode, page } = script.dataset;
  const root = new URL(".", script.src);
  const languages = script.dataset.languages.split(" ");
  const key = "typeee.site.language";

  function preference() {
    try {
      const value = localStorage.getItem(key);
      if (languages.includes(value)) return value;
    } catch { /* Explicit links still work when storage is unavailable. */ }
    return null;
  }

  function detect() {
    const choices = [...(navigator.languages || []), navigator.language];
    if (window.Intl) choices.push(Intl.DateTimeFormat().resolvedOptions().locale);
    for (const locale of choices) {
      const base = locale?.toLowerCase().split(/[-_]/)[0];
      if (base === "cmn") return "zh";
      if (base === "arb") return "ar";
      if (languages.includes(base)) return base;
    }
    return "en";
  }

  function destination(code) {
    const url = new URL((code ? code + "/" : "") + page, root);
    url.search = location.search;
    url.hash = location.hash;
    return url;
  }

  if (mode === "auto") {
    const language = preference() || detect();
    if (language !== "en") {
      location.replace(destination(language));
      return;
    }
  }

  document.addEventListener("DOMContentLoaded", () => {
    // A GitHub Pages 404 may be served at any depth under a localized URL.
    if (mode === "error") {
      const prefix = location.pathname.slice(root.pathname.length).split("/")[0];
      const code = languages.includes(prefix) ? prefix : preference() || detect();
      const template = document.querySelector('template[data-error="' + code + '"]');
      document.documentElement.lang = template.lang;
      document.documentElement.dir = code === "ar" ? "rtl" : "ltr";
      document.title = template.title;
      document.querySelector('meta[property="og:title"]').content = template.title;
      for (const meta of document.querySelectorAll('meta[name="description"], meta[property="og:description"]')) {
        meta.content = template.dataset.description;
      }
      document.body.replaceChildren(template.content.cloneNode(true));
    }

    const menu = document.querySelector(".language");
    const summary = menu.querySelector("summary");
    const automatic = menu.querySelector("button");
    automatic.hidden = false;
    if (!preference() && mode !== "error" && document.documentElement.lang.split("-")[0] === detect()) {
      automatic.dataset.active = "true";
    }

    function choose(code) {
      try {
        if (code) localStorage.setItem(key, code);
        else localStorage.removeItem(key);
      } catch { /* A preference is optional. */ }
      menu.open = false;
    }

    automatic.addEventListener("click", () => {
      choose(null);
      location.assign(mode === "error" ? new URL(detect() + "/", root) : destination(""));
    });
    for (const link of menu.querySelectorAll("[data-language]")) {
      const code = link.dataset.language;
      function updateLink() {
        if (mode !== "error") link.href = destination(code);
      }
      updateLink();
      window.addEventListener("hashchange", updateLink);
      link.addEventListener("click", event => {
        if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
        choose(code);
      });
    }

    document.addEventListener("click", event => {
      if (!menu.contains(event.target)) menu.open = false;
    });
    document.addEventListener("focusin", event => {
      if (!menu.contains(event.target)) menu.open = false;
    });
    menu.addEventListener("keydown", event => {
      if (event.key === "Escape") {
        menu.open = false;
        summary.focus();
      }
    });
    window.addEventListener("languagechange", () => {
      if (!preference() && mode !== "error" && automatic.dataset.active) {
        location.replace(destination(""));
      }
    });
  });
})();
