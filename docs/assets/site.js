/* ePhone docs — theme, search, table of contents, small helpers. */
(() => {
  "use strict";

  const root = document.documentElement;
  const body = document.body;

  /* ------------------------------------------------------------- theme */

  const THEME_KEY = "ephone-docs-theme";
  const themeButton = document.querySelector("[data-theme-toggle]");

  function applyTheme(theme) {
    root.dataset.theme = theme;
    if (themeButton) {
      themeButton.textContent = theme === "light" ? "☀" : "☾";
      themeButton.setAttribute("aria-label", theme === "light" ? "Use dark theme" : "Use light theme");
    }
  }

  let storedTheme = null;
  try {
    storedTheme = window.localStorage.getItem(THEME_KEY);
  } catch (error) {
    storedTheme = null;
  }
  applyTheme(storedTheme === "light" ? "light" : "dark");

  if (themeButton) {
    themeButton.addEventListener("click", () => {
      const next = root.dataset.theme === "light" ? "dark" : "light";
      applyTheme(next);
      try {
        window.localStorage.setItem(THEME_KEY, next);
      } catch (error) {
        /* storage can be blocked; the theme still changes for this page */
      }
    });
  }

  /* ------------------------------------------------------------- mobile menu */

  const menuButton = document.querySelector("[data-menu-toggle]");
  const overlay = document.querySelector(".nav-overlay");
  const sidebar = document.querySelector(".sidebar");
  const mobileNav = window.matchMedia("(max-width: 960px)");

  // Keep the off-canvas sidebar out of the tab order while it is closed.
  function syncSidebarState() {
    if (!sidebar) {
      return;
    }
    const hidden = mobileNav.matches && !body.classList.contains("nav-open");
    sidebar.toggleAttribute("inert", hidden);
    if (hidden) {
      sidebar.setAttribute("aria-hidden", "true");
    } else {
      sidebar.removeAttribute("aria-hidden");
    }
  }

  function closeMenu(restoreFocus) {
    body.classList.remove("nav-open");
    if (menuButton) {
      menuButton.setAttribute("aria-expanded", "false");
    }
    syncSidebarState();
    if (restoreFocus && menuButton) {
      menuButton.focus();
    }
  }

  function openMenu() {
    body.classList.add("nav-open");
    if (menuButton) {
      menuButton.setAttribute("aria-expanded", "true");
    }
    syncSidebarState();
    const firstLink = sidebar && sidebar.querySelector("a");
    if (firstLink) {
      firstLink.focus();
    }
  }

  if (menuButton) {
    menuButton.addEventListener("click", () => {
      if (body.classList.contains("nav-open")) {
        closeMenu(true);
      } else {
        openMenu();
      }
    });
  }
  if (overlay) {
    overlay.addEventListener("click", () => closeMenu(true));
  }
  document.querySelectorAll(".sidebar a").forEach((link) => {
    link.addEventListener("click", () => closeMenu(false));
  });
  if (mobileNav.addEventListener) {
    mobileNav.addEventListener("change", syncSidebarState);
  } else {
    mobileNav.addListener(syncSidebarState);
  }
  syncSidebarState();

  /* ------------------------------------------------------------- active sidebar link */

  let currentPath = window.location.pathname;
  if (currentPath.endsWith("/index.html")) {
    currentPath = currentPath.slice(0, -"index.html".length);
  } else if (!currentPath.endsWith("/")) {
    currentPath += "/";
  }
  document.querySelectorAll(".sidebar a[href]").forEach((link) => {
    const href = link.getAttribute("href");
    if (!href || href.startsWith("http") || href.startsWith("#")) {
      return;
    }
    const target = href.split("#")[0];
    if (target === currentPath) {
      link.classList.add("active");
      link.setAttribute("aria-current", "page");
    }
  });

  /* ------------------------------------------------------------- table of contents */

  const toc = document.querySelector("[data-toc]");
  const headings = Array.from(document.querySelectorAll(".content h2[id], .content h3[id]"));

  if (toc && headings.length > 0) {
    const list = document.createElement("ul");
    const links = [];

    headings.forEach((heading) => {
      const item = document.createElement("li");
      item.className = heading.tagName === "H3" ? "toc-h3" : "toc-h2";
      const link = document.createElement("a");
      link.href = "#" + heading.id;
      link.textContent = heading.textContent.replace("¶", "").trim();
      item.appendChild(link);
      list.appendChild(item);
      links.push(link);
    });

    toc.appendChild(list);

    const setActive = (id) => {
      links.forEach((link) => {
        link.classList.toggle("active", link.getAttribute("href") === "#" + id);
      });
    };

    if ("IntersectionObserver" in window) {
      const observer = new IntersectionObserver(
        (entries) => {
          const visible = entries
            .filter((entry) => entry.isIntersecting)
            .sort((a, b) => a.boundingClientRect.top - b.boundingClientRect.top);
          if (visible.length > 0) {
            setActive(visible[0].target.id);
          }
        },
        { rootMargin: "-15% 0px -70% 0px", threshold: 0 }
      );
      headings.forEach((heading) => observer.observe(heading));
    }

    if (headings[0]) {
      setActive(headings[0].id);
    }
  }

  /* ------------------------------------------------------------- copy code */

  document.querySelectorAll("pre").forEach((pre) => {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "copy-code";
    button.textContent = "copy";
    button.addEventListener("click", async () => {
      const code = pre.querySelector("code");
      const text = code ? code.innerText : pre.innerText;
      try {
        await navigator.clipboard.writeText(text);
        button.textContent = "copied";
      } catch (error) {
        const range = document.createRange();
        range.selectNodeContents(pre);
        const selection = window.getSelection();
        selection.removeAllRanges();
        selection.addRange(range);
        button.textContent = "select + copy";
      }
      window.setTimeout(() => {
        button.textContent = "copy";
      }, 1600);
    });
    pre.appendChild(button);
  });

  document.querySelectorAll("[data-copy]").forEach((button) => {
    button.addEventListener("click", async () => {
      const target = document.querySelector(button.getAttribute("data-copy"));
      if (!target) {
        return;
      }
      try {
        await navigator.clipboard.writeText(target.textContent.trim());
        button.textContent = "copied";
      } catch (error) {
        button.textContent = "select";
      }
      window.setTimeout(() => {
        button.textContent = "copy";
      }, 1600);
    });
  });

  /* ------------------------------------------------------------- search */

  const modal = document.createElement("div");
  modal.className = "search-modal";
  modal.id = "docs-search";
  modal.setAttribute("role", "dialog");
  modal.setAttribute("aria-modal", "true");
  modal.setAttribute("aria-hidden", "true");
  modal.setAttribute("aria-label", "Search the docs");
  modal.innerHTML = `
    <div class="search-box">
      <div class="search-input-wrap">
        <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><circle cx="11" cy="11" r="7"></circle><path d="m20 20-3.5-3.5"></path></svg>
        <input class="search-input" type="search" autocomplete="off" spellcheck="false" placeholder="Search the docs…" aria-label="Search the docs">
        <span class="search-esc">ESC</span>
        <button class="search-close" type="button" aria-label="Close search" data-search-close>×</button>
      </div>
      <div class="search-results" role="listbox" aria-live="polite"></div>
      <div class="search-foot"><span>↵ open</span><span>↑ ↓ move</span><span>esc close</span></div>
    </div>`;
  document.body.appendChild(modal);

  const searchInput = modal.querySelector(".search-input");
  const resultsBox = modal.querySelector(".search-results");
  let index = null;
  let indexPromise = null;
  let selected = 0;
  let currentResults = [];
  let lastSearchFocus = null;

  function escapeHTML(value) {
    const div = document.createElement("div");
    div.textContent = value;
    return div.innerHTML;
  }

  function loadIndex() {
    if (index) {
      return Promise.resolve(index);
    }
    if (!indexPromise) {
      indexPromise = fetch("/ePhone/assets/search-index.json")
        .then((response) => {
          if (!response.ok) {
            throw new Error("search index not found");
          }
          return response.json();
        })
        .then((data) => {
          index = Array.isArray(data) ? data : [];
          return index;
        })
        .catch(() => {
          index = [];
          return index;
        });
    }
    return indexPromise;
  }

  function scoreEntry(entry, terms) {
    const title = (entry.title || "").toLowerCase();
    const section = (entry.section || "").toLowerCase();
    const text = (entry.text || "").toLowerCase();
    let score = 0;
    for (const term of terms) {
      if (title.includes(term)) score += 8;
      if (section.includes(term)) score += 5;
      if (text.includes(term)) score += 2;
    }
    return score;
  }

  function renderResults(query) {
    const terms = query.toLowerCase().split(/\s+/).filter(Boolean);
    if (!index) {
      resultsBox.innerHTML = `<div class="search-empty">Loading…</div>`;
      return;
    }
    if (terms.length === 0) {
      currentResults = index.slice(0, 8);
    } else {
      currentResults = index
        .map((entry) => ({ entry, score: scoreEntry(entry, terms) }))
        .filter((item) => item.score > 0)
        .sort((a, b) => b.score - a.score)
        .slice(0, 18)
        .map((item) => item.entry);
    }
    selected = 0;
    if (currentResults.length === 0) {
      resultsBox.innerHTML = `<div class="search-empty">No result. Try “install”, “Linux”, “core” or “data”.</div>`;
      return;
    }
    resultsBox.innerHTML = currentResults
      .map((entry, position) => {
        const section = entry.section ? `<span class="sr-section">${escapeHTML(entry.section)}</span> · ` : "";
        return `<a class="search-result${position === 0 ? " selected" : ""}" href="${escapeHTML(entry.url)}" role="option">
          <span class="sr-title">${escapeHTML(entry.title)}</span>
          <span class="sr-text">${section}${escapeHTML(entry.text || "")}</span>
        </a>`;
      })
      .join("");
    resultsBox.querySelectorAll(".search-result").forEach((link, position) => {
      link.addEventListener("mouseenter", () => {
        selected = position;
        paintSelection();
      });
    });
  }

  function paintSelection() {
    const links = Array.from(resultsBox.querySelectorAll(".search-result"));
    links.forEach((link, position) => {
      link.classList.toggle("selected", position === selected);
    });
    if (links[selected]) {
      links[selected].scrollIntoView({ block: "nearest" });
    }
  }

  function openSearch() {
    lastSearchFocus = document.activeElement;
    modal.classList.add("open");
    modal.setAttribute("aria-hidden", "false");
    body.style.overflow = "hidden";
    searchInput.value = "";
    renderResults("");
    loadIndex().then(() => renderResults(""));
    window.setTimeout(() => searchInput.focus(), 20);
  }

  function closeSearch() {
    modal.classList.remove("open");
    modal.setAttribute("aria-hidden", "true");
    body.style.overflow = "";
    if (lastSearchFocus && typeof lastSearchFocus.focus === "function") {
      lastSearchFocus.focus();
    }
  }

  document.querySelectorAll("[data-search-open]").forEach((button) => {
    button.setAttribute("aria-haspopup", "dialog");
    button.setAttribute("aria-controls", "docs-search");
    button.addEventListener("click", openSearch);
  });

  modal.querySelector("[data-search-close]").addEventListener("click", closeSearch);

  modal.addEventListener("click", (event) => {
    if (event.target === modal) {
      closeSearch();
    }
  });

  searchInput.addEventListener("input", () => {
    loadIndex().then(() => renderResults(searchInput.value.trim()));
  });

  document.addEventListener("keydown", (event) => {
    const typing = /^(INPUT|TEXTAREA|SELECT)$/.test(document.activeElement.tagName);
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "k") {
      event.preventDefault();
      modal.classList.contains("open") ? closeSearch() : openSearch();
      return;
    }
    if (event.key === "/" && !typing && !modal.classList.contains("open")) {
      event.preventDefault();
      openSearch();
      return;
    }
    if (event.key === "Escape" && body.classList.contains("nav-open")) {
      event.preventDefault();
      closeMenu(true);
      return;
    }
    if (!modal.classList.contains("open")) {
      return;
    }
    if (event.key === "Tab") {
      const focusables = Array.from(modal.querySelectorAll("input, button, a[href]")).filter(
        (element) => element.offsetParent !== null
      );
      if (focusables.length === 0) {
        return;
      }
      const first = focusables[0];
      const last = focusables[focusables.length - 1];
      if (event.shiftKey && document.activeElement === first) {
        event.preventDefault();
        last.focus();
      } else if (!event.shiftKey && document.activeElement === last) {
        event.preventDefault();
        first.focus();
      }
    } else if (event.key === "Escape") {
      event.preventDefault();
      closeSearch();
    } else if (event.key === "ArrowDown") {
      event.preventDefault();
      selected = Math.min(selected + 1, currentResults.length - 1);
      paintSelection();
    } else if (event.key === "ArrowUp") {
      event.preventDefault();
      selected = Math.max(selected - 1, 0);
      paintSelection();
    } else if (event.key === "Enter") {
      const link = resultsBox.querySelectorAll(".search-result")[selected];
      if (link) {
        event.preventDefault();
        window.location.href = link.getAttribute("href");
      }
    }
  });

  /* ------------------------------------------------------------- external links */

  document.querySelectorAll('a[href^="http"]').forEach((link) => {
    if (!link.target) {
      link.target = "_blank";
      link.rel = "noopener noreferrer";
    }
  });
})();
