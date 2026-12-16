(function () {
  var KEY = "applab-ref";

  function clean(value) {
    var code = String(value || "").trim();
    return /^[A-Za-z0-9_-]{1,40}$/.test(code) ? code : "";
  }

  function read() {
    var fromUrl = "";
    try {
      fromUrl = new URLSearchParams(location.search).get("ref") || "";
    } catch (err) {}
    var code = clean(fromUrl);
    if (!code) {
      try { code = clean(sessionStorage.getItem(KEY)); } catch (err) { code = ""; }
    }
    if (code) {
      try { sessionStorage.setItem(KEY, code); } catch (err) {}
    }
    return code;
  }

  function withRef(href) {
    var code = window.applabRef || "";
    if (!code || !href) return href;
    try {
      var url = new URL(href, location.href);
      url.searchParams.set("ref", code);
      return url.toString();
    } catch (err) {
      return href;
    }
  }

  function stampInternal() {
    var code = window.applabRef || "";
    if (!code) return;
    document.querySelectorAll("a[href]").forEach(function (anchor) {
      var href = anchor.getAttribute("href");
      if (!href || href.charAt(0) === "#" || href.indexOf("mailto:") === 0 || href.indexOf("tel:") === 0) return;
      if (anchor.getAttribute("data-ref-skip") === "true") return;
      try {
        var url = new URL(href, location.href);
        if (url.origin !== location.origin) return;
        if (url.searchParams.get("ref") === code) return;
        url.searchParams.set("ref", code);
        anchor.setAttribute("href", url.pathname + url.search + url.hash);
      } catch (err) {}
    });
    var note = document.getElementById("ref-note");
    if (note) {
      note.hidden = false;
      note.textContent = "Referral code \u201c" + code + "\u201d is included on the Join and Become a tester links, and it is sent with your I\u2019ve joined & opted in check-in. It is only a label we store. It does not pay anyone, and it does not change Google Play\u2019s rules.";
    }
  }

  window.applabRef = read();
  window.applabWithRef = withRef;
  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", stampInternal);
  } else {
    stampInternal();
  }
})();
