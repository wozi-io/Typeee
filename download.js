// Each DMG is named for its version, so take the newest link from this stage's update feed.
// On phones and tablets, offer "Send to my Mac" via the share sheet (with a copy fallback)
// instead of downloading an unusable Mac disk image.
(async () => {
  const { src, dataset } = document.currentScript;
  const isTouchDevice = /iPhone|iPad|iPod|Android/i.test(navigator.userAgent)
    || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);

  if (isTouchDevice && dataset.mobileCta) {
    const shareUrl = document.querySelector('link[rel="canonical"]')?.href || location.href;
    const shareTitle = document.title;
    const shareText = dataset.shareText || shareTitle;
    const shareIcon = '<svg width="18" height="18" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M10 13V3m0 0-3.5 3.5M10 3l3.5 3.5"/><path d="M4.5 9.5v6a1.5 1.5 0 0 0 1.5 1.5h8a1.5 1.5 0 0 0 1.5-1.5v-6"/></svg>';

    for (const link of document.querySelectorAll('.cta a.button')) {
      link.href = shareUrl;
      link.setAttribute("role", "button");
      link.innerHTML = shareIcon + "<span></span>";
      const label = link.querySelector("span");
      label.textContent = dataset.mobileCta;

      let resetTimer;
      const confirmCopied = () => {
        if (!dataset.copied) return;
        label.textContent = dataset.copied;
        clearTimeout(resetTimer);
        resetTimer = setTimeout(() => { label.textContent = dataset.mobileCta; }, 2500);
      };

      link.addEventListener("click", async event => {
        event.preventDefault();
        if (navigator.share) {
          try {
            await navigator.share({ title: shareTitle, text: shareText, url: shareUrl });
            return;
          } catch (error) {
            if (error?.name === "AbortError") return;
          }
        }
        if (navigator.clipboard?.writeText) {
          try {
            await navigator.clipboard.writeText(shareUrl);
            confirmCopied();
            return;
          } catch { /* Fall through to email handoff. */ }
        }
        location.href = `mailto:?subject=${encodeURIComponent(shareTitle)}&body=${encodeURIComponent(shareText + "\n" + shareUrl)}`;
      });
    }
    return;
  }

  const dmg = /^https:\/\/github\.com\/wozi-io\/Typeee\/releases\/download\/v(\d+\.\d+\.\d+(?:-beta\.\d+)?)\/Typeee(?:-\1)?\.dmg$/;
  try {
    const response = await fetch(new URL(dataset.feed, src));
    if (!response.ok) return;
    const feed = new DOMParser().parseFromString(await response.text(), "text/xml");
    const url = feed.querySelector("enclosure")?.getAttribute("url");
    if (!dmg.test(url)) return;
    for (const link of document.querySelectorAll('a[href$=".dmg"]')) link.href = url;
  } catch { /* Keep the built-in link. */ }
})();
