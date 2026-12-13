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
- Each of the three demo examples is a hurried draft and its correction in one string. Write changes as `[before|after]` and missing words as `[|added ]`. Start a change with `~`, as in `[~recieved|received]`, only if a spell checker would underline it.
- Show what a spell checker misses, such as grammar, a wrong word or a missing verb. Keep the writer’s tone and slang, such as “u” and “lol”. The build requires at least one `~` change and more changes without it. Keep the text short enough for a phone.
- Use mistakes people really make on that language’s keyboard. In Chinese and Japanese, both sides must be choices an input method offers for the same keystrokes, such as 在 for 再 or 取った for 撮った. Never swap in a character that only looks similar, such as 夭 for 天. A half-typed ending such as 行きまs works too. Elsewhere, use slipped or swapped keys, missing accents and common spelling mix-ups.
- Apply the same rule to `mini` and `postSub`. If you change the mistake in `postSub`, check that `swap` still describes how to fix it.
- Match each localized share card to the headline. The 1200 × 630 PNG files are in `assets/`.

## Switching the call to action

`STAGE` in `build.py` sets what the home page offers. Change it, rebuild and commit.

| Stage | Button | Link |
| --- | --- | --- |
| `soon` | **Get notified at launch** | The GitHub repository |
| `beta` | **Download the latest beta** | The DMG in `v2/test/appcast.xml` |
| `stable` | **Download for Mac** | The DMG in `v2/appcast.xml` |

Switch to `stable` after the first stable version is in `v2/appcast.xml`. The build stops if that feed is missing. Catalog keys ending in `Live` replace the key they’re named after in both released stages, such as `previewLive` for `preview`. Keys ending in `Beta` then apply on top during the beta.

Each DMG has its version in the file name. The build writes the current link into the page, and `download.js` replaces it with the newest one from the feed, so new releases need no website change.

## Checking the result

Open the root URL to test preferred languages. The first supported browser preference wins, with English as the fallback. A manual choice is stored in that browser under `typeee.site.language`. Automatic clears it.

Open `/en/`, `/zh/`, `/hi/`, `/es/`, `/ar/`, `/fr/`, `/ko/` or `/ja/` to test an explicit language independently of browser preferences. Try switching languages from a nested blog post and from `#demo`. Check the keyboard, all three corrections and Undo, including Arabic in right-to-left layout.

The build reads `CNAME` for canonical links, language alternates, share cards and the sitemap. It uses the GitHub project URL when `CNAME` is absent. Rebuild after a domain change.
