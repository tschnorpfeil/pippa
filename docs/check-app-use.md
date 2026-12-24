# The real-window test of `app_use`

`scripts/check-app-use.sh` proves what no other check can: that Pippa's limits in other apps hold in a real window. It
works only in a small test app that it builds and starts itself, with made-up content. It never looks into another app's
window, and it runs in an empty home folder, so your Pippa is neither read nor changed.

**Before you start it**

1. Unlock the Mac and stay logged in.
2. Allow Accessibility for the app you start it from (T3 Code, Terminal …): System Settings → Privacy & Security →
   Accessibility. The script never asks for it and changes no permission.
3. Build once, so that the run does not have to: `swift build --package-path app -j 3`.
4. Close or finish what must not be interrupted. For up to three minutes nobody may touch mouse or keyboard.

**What you see**

1. "Building. Nothing opens yet.", at most two minutes, usually a few seconds.
2. "In 5 seconds a small window … opens." Take your hands off now.
3. A window called "Testfenster" in front of the others. In it fields fill in, a menu and a sheet open and close, the
   window moves once and disappears once. The app you were in keeps the keyboard. Each guard prints PASS or FAIL.
4. One line in plain words at the end. Then the test app is closed and its folder is deleted.

| Last line | Meaning |
| --- | --- |
| `PASS` (exit 0) | Every guard held. |
| `FAIL` (exit 1) | At least one did not; it is marked FAIL above with what was found. Also: not finished after three minutes. |
| `NOT RUN` (exit 75) | It says why: screen locked, Accessibility missing, not built. No window was opened. |
| `NOT RUN TO THE END` (exit 75) | You touched mouse or keyboard, the screen was locked, or it was stopped. Start it again. |

The first key, click or movement ends the run at once and closes the test app; that is also how you stop it. The whole
script takes at most five minutes.
