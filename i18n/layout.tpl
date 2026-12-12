<!doctype html>
<html lang="$tag" dir="$dir">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="theme-color" media="(prefers-color-scheme: light)" content="#f1f9ff">
  <meta name="theme-color" media="(prefers-color-scheme: dark)" content="#071139">
  <title>$title</title>
  <meta name="description" content="$description">
$links
  <meta property="og:title" content="$title">
  <meta property="og:description" content="$description">
  <meta property="og:type" content="website">
  <meta property="og:url" content="$canonical">
  <meta property="og:image" content="$share">
  <meta property="og:image:alt" content="$imageAlt">
  <meta name="twitter:card" content="summary_large_image">
  <link rel="icon" href="${root}assets/icon.svg" type="image/svg+xml">
  <link rel="apple-touch-icon" href="${root}assets/icon.png">
  <link rel="preload" href="${root}assets/nunito.woff2" as="font" type="font/woff2" crossorigin>
  <script src="${root}language.js?h=$langHash" data-page="$route" data-mode="$mode" data-languages="$languages"></script>
  <link rel="stylesheet" href="${root}styles.css?h=$cssHash">$demoScript
</head>
<body class="$bodyClass">
  <a href="#main" class="skip">$skip</a>
  <header class="topbar">
    <a href="$home" dir="ltr" class="brand" aria-label="$brand">Typeee<span></span></a>
    <nav aria-label="$nav">
      <a href="${section}#how-it-works">$how</a>
      <a href="${section}#privacy">$privacy</a>
      <a href="${section}#faq">$faq</a>
    </nav>
    <details class="language">
      <summary aria-label="$language · $short" title="$language">
        <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" aria-hidden="true">
          <circle cx="12" cy="12" r="9.5"/><ellipse cx="12" cy="12" rx="4.35" ry="9.5"/><path d="M2.5 12h19"/>
        </svg>
        <span dir="auto">$short</span>
        <svg width="11" height="7" viewBox="0 0 11 7" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m1 1.25 4.5 4.5L10 1.25"/></svg>
      </summary>
      <div class="language-list">
        <button type="button" hidden>$automatic</button>
$choices
      </div>
    </details>
    <a class="button github" dir="ltr" href="https://github.com/wozi-io/Typeee"><svg width="20" height="20" viewBox="0 0 16 16" fill="currentColor" aria-hidden="true"><path d="M8 0C3.58 0 0 3.58 0 8a8 8 0 0 0 5.47 7.59c.4.07.55-.17.55-.38l-.01-1.49c-2.23.48-2.7-.94-2.7-.94-.36-.92-.89-1.17-.89-1.17-.73-.5.06-.49.06-.49.8.06 1.22.83 1.22.83.72 1.23 1.88.87 2.34.67.07-.52.28-.87.51-1.07-1.78-.2-3.65-.89-3.65-3.95 0-.88.31-1.59.82-2.15-.08-.2-.35-1.01.08-2.12 0 0 .67-.21 2.2.82a7.66 7.66 0 0 1 4 0c1.53-1.03 2.2-.82 2.2-.82.43 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.74-3.66 3.94.29.25.54.74.54 1.49l-.01 2.18c0 .21.15.46.55.38A8 8 0 0 0 16 8a8 8 0 0 0-8-8Z"/></svg> GitHub <svg width="15" height="15" viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="M4 12 12 4m-8 0h8v8" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/></svg></a>
  </header>
  <main id="main">
$content  </main>
  <footer>
    <div class="footer-brand">
      <a href="$home" dir="ltr" class="brand" aria-label="$brand"><img src="${root}assets/icon.svg" class="face" alt="" width="36" height="36">Typeee</a>
      <span>© 2026 Wozi</span>
    </div>
    <nav aria-label="$footer">
      <a href="${linkBase}blog/">$blog</a>
      <a href="${linkBase}privacy.html">$policy</a>
      <a href="${linkBase}security.html">$security</a>
      <a href="https://github.com/wozi-io/Typeee/issues">$feedback</a>
      <a href="https://discord.gg/6JtWA93hJ3">Discord</a>
      <a href="https://x.com/JustTypeee">X</a>
      <a href="mailto:typeee@wozi.io">$email</a>
    </nav>
  </footer>
</body>
</html>
