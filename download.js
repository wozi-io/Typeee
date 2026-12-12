// Each DMG is named for its version, so take the current link from the stable update feed.
// If that fails, the link still opens the latest release on GitHub.
(async () => {
  const latest = "https://github.com/wozi-io/Typeee/releases/latest";
  const dmg = /^https:\/\/github\.com\/wozi-io\/Typeee\/releases\/download\/v(\d+\.\d+\.\d+)\/Typeee-\1\.dmg$/;
  try {
    const response = await fetch(new URL("v2/appcast.xml", document.currentScript.src));
    if (!response.ok) return;
    const feed = new DOMParser().parseFromString(await response.text(), "text/xml");
    const url = feed.querySelector("enclosure")?.getAttribute("url");
    if (!dmg.test(url)) return;
    for (const link of document.querySelectorAll('a[href="' + latest + '"]')) link.href = url;
  } catch { /* Keep the link to the latest release. */ }
})();
