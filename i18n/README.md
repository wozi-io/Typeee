# Typeee website translations

GitHub Pages serves the checked-in files on `gh-pages`. Edit the UTF-8 catalogs here for copy and the `.tpl` files for shared markup. The root styles and scripts are shared across languages.

Run these commands from the site root with Python 3.9 or later.

```sh
python3 i18n/build.py
python3 -m http.server 8000 --bind 127.0.0.1
```

The build checks catalog keys, copy placeholders, demo examples and social cards. It regenerates the HTML and sitemap and updates script and stylesheet hashes. Commit the source and the generated output together.

## Copy and examples

- Match the keys in `en.json`. Copy is escaped before it goes into the HTML.
- Keep the named link and emphasis tokens, such as `[repo]…[/repo]` and `[mark]…[/mark]`. Move them to suit the translation.
- Each of the three demo examples has three paragraphs separated by blank lines and two `[mistake|correction]` pairs. Keep the text short enough for a phone.
- Match each localized share card to the headline. The 1200 × 630 PNG files are in `assets/`.

## Switching the call to action at launch

The home page shows **Get notified at launch** until the Mac app ships. After the first stable version is on [GitHub](https://github.com/wozi-io/Typeee/releases/latest) and in `v2/appcast.xml`, set `RELEASED = True` in `build.py`, rebuild and commit. The button becomes **Download for Mac**, and every catalog key ending in `Live` replaces the key it's named after, such as `getALive` for `getA`.

Each DMG has its version in the file name. `download.js` reads the current link from `v2/appcast.xml`, so new releases need no website change. Without JavaScript or the feed, the button opens the latest release on GitHub.

## Checking the result

Open the root URL to test preferred languages. The first supported browser preference wins, with English as the fallback. A manual choice is stored in that browser under `typeee.site.language`. Automatic clears it.

Open `/en/`, `/zh/`, `/hi/`, `/es/`, `/ar/`, `/fr/`, `/ko/` or `/ja/` to test an explicit language independently of browser preferences. Try switching languages from a nested blog post and from `#demo`. Check the keyboard, all three corrections and Undo, including Arabic in right-to-left layout.

The build reads `CNAME` for canonical links, language alternates, share cards and the sitemap. It uses the GitHub project URL when `CNAME` is absent. Rebuild after a domain change.
