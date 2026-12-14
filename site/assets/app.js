// Small progressive enhancements. The page is complete without this script.
(() => {
  document.documentElement.classList.add("js");

  // Nav border once the page scrolls.
  const nav = document.querySelector(".nav");
  const onScroll = () => nav && nav.classList.toggle("is-scrolled", window.scrollY > 8);
  window.addEventListener("scroll", onScroll, { passive: true });
  onScroll();

  // Fade sections in as they enter the viewport.
  const items = document.querySelectorAll(".reveal");
  if ("IntersectionObserver" in window) {
    const io = new IntersectionObserver((entries) => {
      for (const e of entries) {
        if (e.isIntersecting) { e.target.classList.add("is-in"); io.unobserve(e.target); }
      }
    }, { rootMargin: "0px 0px -8% 0px", threshold: 0.08 });
    items.forEach((el) => io.observe(el));
  } else {
    items.forEach((el) => el.classList.add("is-in"));
  }

  // Offer the download that fits this device. Without the script the Mac one shows.
  // An iPad asks for desktop sites and calls itself a Mac, so touch points tell them apart.
  const osBlocks = [...document.querySelectorAll(".os[data-os]")];
  if (osBlocks.length) {
    const ua = navigator.userAgent;
    // An Android tablet asks for desktop sites too, as a Linux computer with a touch screen.
    const os = /Android/i.test(ua) || (/Linux/.test(ua) && !/CrOS/.test(ua) && navigator.maxTouchPoints > 1) ? "android"
      : /iPhone|iPad|iPod/.test(ua) || (/Macintosh/.test(ua) && navigator.maxTouchPoints > 1) ? "ios"
      : /Macintosh/.test(ua) ? "mac" : "other";
    // Other systems get the Mac buttons (that's the computer Farhand controls) with their own note.
    const buttons = os === "other" ? "mac" : os;
    const phone = os === "android" || os === "ios";
    for (const el of osBlocks) {
      // The Mac page has two states only: on a phone, or anywhere you can use the download.
      if (osBlocks.some((b) => b.dataset.os === "phone")) el.hidden = (el.dataset.os === "phone") !== phone;
      else el.hidden = el.dataset.os !== (el.tagName === "DIV" ? buttons : os);
    }
    document.documentElement.dataset.os = os;
    // Mark the card for this device. On Windows or Linux none of the three is "yours".
    document.querySelector(`[data-os-card="${os}"]`)?.classList.add("is-yours");
  }

  for (const btn of document.querySelectorAll("[data-copy]")) {
    btn.addEventListener("click", () => {
      const link = btn.dataset.copy;
      const show = (text) => { btn.textContent = text; };
      if (navigator.clipboard) navigator.clipboard.writeText(link).then(() => show("Link copied"), () => show(link));
      else show(link);
    });
  }

  // The phone menu closes when you pick something or press Escape.
  const menu = document.querySelector(".menu");
  if (menu) {
    menu.addEventListener("click", (e) => { if (e.target.closest("a")) menu.open = false; });
    document.addEventListener("keydown", (e) => { if (e.key === "Escape") menu.open = false; });
  }

  // Accessible tabs for the input modes (arrow keys, Home/End).
  document.querySelectorAll("[data-tabs]").forEach((root) => {
    const tabs = [...root.querySelectorAll('[role="tab"]')];
    const select = (tab, focus) => {
      for (const t of tabs) {
        const on = t === tab;
        t.setAttribute("aria-selected", String(on));
        t.tabIndex = on ? 0 : -1;
        const pane = document.getElementById(t.getAttribute("aria-controls"));
        if (pane) pane.hidden = !on;
      }
      if (focus) tab.focus();
    };
    tabs.forEach((t, i) => {
      t.addEventListener("click", () => select(t, false));
      t.addEventListener("keydown", (e) => {
        const n = tabs.length;
        const next = { ArrowRight: (i + 1) % n, ArrowLeft: (i - 1 + n) % n, Home: 0, End: n - 1 }[e.key];
        if (next !== undefined) { e.preventDefault(); select(tabs[next], true); }
      });
    });
  });

  // Mac releases: version on the download button and the full list, from the same
  // releases.json the release script publishes. Without it the button still works
  // (/downloads/latest.dmg redirects to the newest DMG).
  const rows = document.querySelector("[data-releases-rows]");
  const dmgButtons = document.querySelectorAll("[data-latest-dmg]");
  if ((rows || dmgButtons.length) && "fetch" in window) {
    fetch("/downloads/releases.json", { cache: "no-cache" })
      .then((r) => (r.ok ? r.json() : Promise.reject(r.status)))
      .then(({ releases }) => {
        const valid = (releases || []).filter((r) => typeof r.dmg === "string" && /^[A-Za-z0-9._-]+\.dmg$/.test(r.dmg));
        if (!valid.length) return;
        const mb = (b) => (b / 1048576).toFixed(1) + " MB";
        const day = (d) => {
          const t = new Date(d + "T00:00:00Z");
          return isNaN(t) ? String(d) : t.toLocaleDateString(undefined, { year: "numeric", month: "short", day: "numeric", timeZone: "UTC" });
        };
        const latest = valid[0];
        for (const btn of dmgButtons) {
          btn.href = "/downloads/" + latest.dmg + "?src=site";
          if (btn.dataset.latestDmg === "version") btn.textContent = "Download for Mac · " + latest.version;
        }
        const meta = document.querySelector("[data-latest-meta]");
        if (meta) meta.textContent = `Version ${latest.version} · ${day(latest.date)} · ${mb(latest.dmg_bytes)}`;
        if (!rows) return;
        const limit = Number(rows.dataset.limit) || valid.length;
        const more = document.querySelector("[data-releases-more]");
        if (more && valid.length > limit) more.hidden = false;
        for (const [i, r] of valid.slice(0, limit).entries()) {
          const tr = document.createElement("tr");
          const cells = [String(r.version), day(r.date), "macOS " + (r.minimum_macos || "14.0").replace(/\.0$/, "") + "+", r.dmg_bytes ? mb(r.dmg_bytes) : ""];
          for (const text of cells) { const td = document.createElement("td"); td.textContent = text; tr.appendChild(td); }
          if (i === 0) { const tag = document.createElement("span"); tag.className = "tag"; tag.textContent = "Latest"; tr.firstChild.appendChild(tag); }
          const td = document.createElement("td");
          const a = document.createElement("a");
          a.href = "/downloads/" + r.dmg + "?src=site"; a.textContent = "Download"; a.setAttribute("aria-label", "Download Farhand " + r.version);
          td.appendChild(a); tr.appendChild(td); rows.appendChild(tr);
        }
        rows.closest("[data-releases]").hidden = false;
      })
      .catch(() => {});
  }

  // Android: the version and size on the download buttons, from the android.json the release script publishes.
  // Without it the buttons still work (/downloads/latest.apk redirects to the newest APK).
  const apkButtons = document.querySelectorAll("[data-latest-apk]");
  if (apkButtons.length && "fetch" in window) {
    fetch("/downloads/android.json", { cache: "no-cache" })
      .then((r) => (r.ok ? r.json() : Promise.reject(r.status)))
      .then(({ latest }) => {
        if (!latest || typeof latest.apk !== "string" || !/^[A-Za-z0-9._-]+\.apk$/.test(latest.apk)) return;
        apkButtons.forEach((b) => { b.textContent = "Download for Android · " + latest.version; });
        const meta = document.querySelector("[data-latest-apk-meta]");
        if (meta && latest.bytes) meta.textContent = `Version ${latest.version} · ${(latest.bytes / 1048576).toFixed(1)} MB · Android 8 or later`;
      })
      .catch(() => {});
  }

  // Anonymous page-view and click counts (docs/telemetry.md, "Website"). No cookie, no storage, no IP or
  // identifier is kept; the server adds one to a daily total. Skipped when the browser sends Do Not Track
  // or Global Privacy Control.
  const optOut = navigator.doNotTrack === "1" || window.doNotTrack === "1" || navigator.globalPrivacyControl === true;
  const beacon = (body) => {
    if (optOut || !navigator.sendBeacon || !/^https?:$/.test(location.protocol)) return;
    try { navigator.sendBeacon("/api/v1/web/hit", JSON.stringify(body)); } catch (e) { /* analytics never breaks the page */ }
  };
  beacon({ p: location.pathname, r: document.referrer });
  document.addEventListener("click", (e) => {
    const el = e.target instanceof Element ? e.target.closest("[data-track]") : null;
    if (el) beacon({ p: location.pathname, e: el.getAttribute("data-track") });
  });
})();
