// Each DMG is named for its version, so take the newest link from this stage's update feed.
// If that fails, the page keeps the DMG it was built with. Typeee updates itself from there.
(async () => {
  const { src, dataset } = document.currentScript;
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
