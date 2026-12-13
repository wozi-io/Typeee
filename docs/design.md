# Typeee's design principles

**After initial setup, Typeee stays out of your way.** You double-tap to fix text in place, keep typing to accept or double-tap again to undo. Once it is set up, it should just work without a window to open or settings to manage.

## What this means for contributors

- Keep the interface out of the user's writing. Do not add floating toolbars, rewrite menus, side panels or diff windows. Status feedback should stay small and stay optional through the menu bar.
- Prefer one good default over another setting. Do not add toggles or per-app rules when better default behavior can solve the problem. Every row in Settings has to earn its place.
- Keep configuration in setup, not in daily use. After granting Accessibility access and choosing a provider, Typeee should work across apps without asking the user to pick a tone or action on each fix.
- Keep the interaction predictable. The shortcut should behave the same way everywhere and cancel cleanly if the user keeps typing, clicks or switches apps.

A proposal that adds extra UI or complicated settings fails these principles, even if the feature is useful on its own.

## Performance after the first release

**Speed and latency are the main focus after the first release.** When an app has almost no UI, response time is the experience. If a fix finishes fast, you keep your rhythm. If it lags, you stop writing and wait for a tool.

Once v1 ships, prioritize cutting end-to-end latency and showing the first edit sooner over adding new features. Focus on prewarming, field capture, streaming edits and paste verification, and measure changes against real response times.
