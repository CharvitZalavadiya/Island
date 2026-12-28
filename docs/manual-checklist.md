# Island: hands-on checklist

The automated tests cover the logic. These are the things only a person at the Mac can check: the notch window, hover and
swipe, permission prompts, the camera light, dragging files, and the keep-awake safety net. Numbers like #6 are Notchy's
feature numbers that you picked.

## Before you start

- [ ] Build and open it: `scripts/build-app.sh && open build/Island.app` (nothing shows until you hover the notch).
- [ ] For keep awake (#8) install the sudoers rule once, yourself: `scripts/install-sudoers.sh` (preview it first with `scripts/install-sudoers.sh --print`).
- [ ] To check the Pomodoro timer quickly, open it with minutes treated as seconds: `open build/Island.app --args --fast-pomodoro`.
- [ ] To see every wing at once: `open build/Island.app --args --debug-wings`.
- [ ] macOS will ask for these when you first use them: Focus status, access to the Desktop folder, and the camera. Say yes to all three.

## The island itself (#58)

- [ ] Nothing is visible while it is collapsed and nothing is running.
- [ ] Hovering the notch opens the island; moving away closes it after about 0.4 s.
- [ ] A two-finger swipe left and right changes tabs.
- [ ] While collapsed, the menu bar items beside the notch still respond to clicks.
- [ ] The gear menu and right-click both offer Settings… and Quit Island, and Quit works.
- [ ] Changing the display arrangement in System Settings moves the island to the right place.
- [ ] Only one copy runs: with Island open, `open -n build/Island.app` (or opening a second copy from another folder) leaves a single Island, and a running keep-awake session is not ended by the second launch.

## Pomodoro (#6)

- [ ] Start in the Focus tab: the countdown runs and the mascot and time show beside the notch while the island is closed.
- [ ] At the end a sound plays and the mascot celebrates for about 5 seconds.
- [ ] With "start the next session automatically" on, the break starts by itself; with it off, it waits for Start.
- [ ] Pause, Resume, Reset and Skip behave. Stopwatch mode counts up.
- [ ] Today's bar in the 7-day chart grows after a finished focus session.
- [ ] A different mascot in Settings shows straight away; with Shuffle on, each session gets a different one.

## Focus indicator (#7)

- [ ] Turn on a Focus mode (for example Do Not Disturb): a small moon appears beside the notch within a few seconds.

## Keep awake (#8)

Read what the Mac is doing at any time with `pmset -g | grep SleepDisabled` (1 = kept awake, 0 = normal).

- [ ] Type 1 in the minutes box and press Start: it shows 1, and returns to 0 after a minute.
- [ ] Start, then Stop: it returns to 0 straight away.
- [ ] Leave the box empty, Start, then quit Island: it returns to 0.
- [ ] Leave the box empty, Start, then `kill -9` Island: it stays at 1. Open Island again: it returns to 0 (the accepted gap).
- [ ] Type `abc`: a message appears and nothing changes.
- [ ] If `stayawake` in a terminal has it on, Island shows "On (started outside Island)" and Stop turns it off.
- [ ] You can type in the minutes box.
- [ ] If it will not start, the message tells you to run `scripts/install-sudoers.sh`.

## Clipboard (#11, #12, #17, #19)

- [ ] Copy some text, a link, `#FF8800` and an email address: each shows up, with Open, Copy RGB and Email buttons.
- [ ] Copy a screenshot (⌃⌘⇧4) and search for a word that is in it. The first one can take a while to become searchable.
- [ ] Copy a password from a password manager: it must not appear.
- [ ] Pin an item, press Clear: the pin stays, the rest goes.
- [ ] Click an item: the clipboard changes, nothing is pasted, and the list does not reorder.
- [ ] You can type in the search box.

## Shelf (#13, #14, #15, #16, #18)

- [ ] Drag two files toward the notch: the island opens on Shelf and they appear. They are still there after restarting Island.
- [ ] Drag one out into a folder: it is copied, and the original is untouched.
- [ ] Take a screenshot (⌘⇧4): it appears on the shelf with a badge, and the pill flashes. macOS asks about the Desktop folder the first time.
- [ ] ⋯ ▸ Convert to JPEG on a PNG: a new file appears beside it and the original is intact. Converting to the same format makes "name 2".
- [ ] Zip then Unzip a folder: the results are numbered and nothing is overwritten.
- [ ] AirDrop… opens the system picker.
- [ ] Move an original away: the item still finds it. Delete one: its tile turns grey.

## Stats (#28)

- [ ] CPU, memory and network readings move; a big download shows in Download.
- [ ] After collapsing the island there are no periodic wakeups (`sample Island 1`).

## Camera (#53)

- [ ] The first visit asks for permission, then shows a mirrored live picture.
- [ ] The green camera light goes off when you change tab and when the island closes.
- [ ] With the permission off in System Settings, the tab shows a message and a button, with no crash and no light.

## Apps (#56)

- [ ] Add app… (it starts in /Applications) pins apps; dropping an .app on the open Apps tab pins it.
- [ ] Clicking opens the app. Dragging one tile onto another reorders them, and the order survives a restart.
- [ ] Right-click: Show in Finder and Unpin.
- [ ] Move an app out of its folder: its tile dims and clicking explains.

## Focus mode

- [ ] Open the island and click the **card button** (next to Max). Everything else on the screen blurs and dims, and the island becomes a big black card in the middle of the screen (95% of the width, as tall as fits below the notch), with a visible gap of blurred background between the notch and the top of the card: they must not run together. On a display without a notch the card sits just below the menu bar. The tabs work in it as usual (try the Tools and Browser tabs, and typing in a text box).
- [ ] Press **Esc**: the blur goes, and the island is back as it was (if you had it open it is open, then closes by itself when the pointer is away; if it was pinned or Max it still is). The app you were working in has the keyboard again: type a letter and it lands there.
- [ ] Do it again and click on the blur outside the card (top, bottom, a corner): same result, and the click does not reach the app underneath (nothing there is clicked or selected).
- [ ] Press **⌘Tab** to another app while it is on: focus mode ends and that app keeps the keyboard.
- [ ] Try it while an app is in full screen (its own space): the blur and the card appear over it, and Esc brings you back to it. Try it with a second display plugged in: only the island's own display is blurred.
- [ ] In focus mode, Tools ▸ Tap gestures ▸ choose an app: the file chooser opens in front of the card. In the Browser tab a page's alert (any site that shows one) also appears in front. The gear menu ▸ Settings… ends focus mode and opens Settings.
- [ ] Max and Pin are not shown in focus mode; the card button is highlighted, and clicking it leaves too. Esc inside a text box leaves focus mode as well (that is on purpose).

## GitHub: changed files and branches

- [ ] In the GitHub tab open a pull request for review (My PRs or Reviews, or a link pasted into Search) at the usual island size: the review looks as before, with one extra line saying to open Max or focus mode to read the changed files.
- [ ] Switch to **Max** (arrows button) with the review still open: the review moves into a narrow column on the left and the changed files appear beside it: a file list (letters A, M, D, R for added, modified, deleted, renamed, with +/− counts) and every file's changes under each other. Compare one file with the same pull request's *Files changed* tab on github.com: the same lines, the same added and removed ones, the same line numbers.
- [ ] Open a pull request with several files and check that EVERY file shows its changes under its name bar (an empty box under a name bar is a bug, not a short file).
- [ ] Click the *Filter files by name* box above the list (it does not take the keyboard until you click it) and type part of a file's name or folder: only the matching files stay, in the list and below it, and the top line says "showing N". Capitals do not matter; two words must both match; a renamed file is found by its old name too. Type something no file has: it says so and offers *Show all files*. Clear the box (or press its cross): every file is back. The island's letter shortcuts (F, M, P) do not fire while you type there.
- [ ] Click a file in the list: the changes scroll to it. Click a file's name bar: it folds. *Fold all* and *Unfold all* work. The name bar stays at the top while that file's lines scroll under it. Long lines wrap; you can select and copy text from the diff.
- [ ] Open a pull request that renames a file, one with an image or other binary file, and (if you can find one) one with a very large generated file: each says what it is (renamed, or that GitHub does not send the changes) instead of showing an empty box. A pull request with more than a hundred files lists them all.
- [ ] Try **focus mode** (card button) on the same review: the same view, bigger. Leaving Max or focus mode with the review open goes back to the single column and nothing is lost (your comment is still in its box).
- [ ] New PR: choose a repository, push a new branch to it from a terminal (`git push -u origin my-new-branch`), then open the *merge from* list in the island: the new branch is there (a small spinner shows while it looks) and it is the first one in the list, with "pushed a few seconds ago". Open it again after another push: still there, without choosing the repository again.
- [ ] The *merge from* list shows at most the 20 most recently pushed branches, newest first, and (when there are that many) a line saying to type to search all of them. The *into* list starts with the default branch, and the default branch is there even when it was not pushed to lately. A branch that was merged and deleted is not in either list.
- [ ] In *merge from*, type part of the name of an OLD branch (one that is not among the 20): the recent ones that match are filtered at once, a small spinner shows, and about a second after you stop typing the old branch appears in the list. Keep typing quickly: nothing is asked until you pause. Capitals do not matter, and a word from the middle of the name finds it. Choose it: it works like any other, and shows (marked) the next time you open the list.
- [ ] Type something no branch has: it says no branch has that in its name. Clear the box: the 20 recent ones come back at once. Close the list while a search is waiting: nothing is asked.
- [ ] Switch your Wi-Fi off, choose a repository, then open the branch list: it says it could not load the branches and offers *Try again* (not "no other branches"); switch Wi-Fi on and press it. Do the same while typing a name: it says it could not search, with *Try again*.

## Keyboard shortcuts

- [ ] Open the island and press **F** without clicking it: nothing happens in Island (your keys still go to the app you are in; that is on purpose, so hovering the notch never steals your typing). Now **click** anywhere on the open island and press **F**: focus mode opens. Press **F** again: it leaves.
- [ ] Click the island, press **M**: the island switches to Max and back with the next **M**. **P** pins it (the pin icon fills) and unpins. **⌘,** opens Settings (from focus mode too: focus mode ends first).
- [ ] Click into a text box in the island (a task, the clipboard search, the browser's address bar) and type the word "map frog": no shortcut fires, the letters are typed. **⌘,** still opens Settings from inside a text box. In the Browser tab, click into the page and type: the letters go to the page.
- [ ] Click the island, then move the pointer away and wait for it to close: your other app has the keyboard again (type a letter and it lands there, with no click needed). Do the same with Settings open and in front: the island closing must not pull the keyboard away from the Settings window.
- [ ] M and P do nothing in focus mode (the buttons are not there). Holding F down toggles only once.

## Permissions across rebuilds

- [ ] Quit Island, run `scripts/build-app.sh` and open the new build: the line at the end says which certificate signed it, and macOS does not ask again for Calendar, Camera or folders you already allowed. Do it a second time: the same certificate again, no new questions.
- [ ] With another copy in /Applications that is signed differently, the script prints the note about it. Open both in turn to see the repeated questions the note warns about; then keep one copy only.

## Slide gestures (Tools tab)

These need a real trackpad and your fingers, so they can only be checked by hand. The gestures are on from the start; the switch in the popup turns them off.

- [ ] In the Tools tab there are five tiles in a row: the colour picker, the keyboard lock, **Slide gestures** (pink-purple), **Tap gestures** (blue) and **App lock** (lime). Hovering one names it and says whether it is on. Click **Slide gestures**: a card opens over the tab (the player is behind it) with a picture of the pad, and a close button at its top right. Closing it, or leaving the tab, closes it. Hovering the tile names it; its ring is full while the gestures are on.
- [ ] With the card open, touch the pad: a dot shows where your finger is. Touch the right-hand edge at the top: the dot is at the top right (if it is upside down, the pad's up and down are the wrong way round and that needs fixing). The picture has the shape of your pad.
- [ ] With the gestures on (they are at first; switch them off and on again to check the switch), slide one finger up the right edge: the volume goes up with a small indicator under the notch, down when you slide down. The pointer stays where it was while you slide, and moves normally again the moment you lift.
- [ ] The left edge does the same for the brightness of the built-in screen.
- [ ] The top edge starts as the **keyboard light** (it is orange in the picture, with a small light symbol): slide one finger right along the top edge of the pad and the keyboard backlight gets brighter, left and it gets dimmer, with a small indicator under the notch (light symbol and a percentage). The pointer stays still while you slide. Slide to the far left: the light goes off (the symbol changes to the dim one); slide back: it comes on. After you lift your finger, the level stays (wait for the keyboard to dim by itself when idle and touch a key: it comes back at the level you set, not at some older one). If you had set the top edge to **Skip** before, it is still Skip until you pick **Keyboard** on the top edge once.
- [ ] In the Slide gestures card the five choices for an edge (Off, Volume, Brightness, Keyboard, Skip) are three on the first line and two on the second, every name in full, and the card still fits without anything cut off at the bottom. On a Mac without a backlit keyboard (or with the backlight switched off in System Settings) sliding the top edge says there is no backlight to change, once.
- [ ] Set an edge to **Skip** (the top edge, say). With a song or video playing in an app that allows moving through it, slide along that edge: it skips ahead (right) or back (left), and lands where you let go. With nothing playing the indicator says so.
- [ ] Moving the pointer normally still works everywhere, including from the very edge of the pad into the middle. Tapping and clicking on the edge still works. Two-finger scrolling near an edge does not change the volume.
- [ ] Click another edge in the picture, give it another job (or Off), reverse its direction, change the width and the speed: each takes effect straight away and is still there after quitting and opening Island.
- [ ] With the gestures on, quit Island in the middle of a slide (or switch them off): the pointer is free again.
- [ ] If macOS asks for a permission the first time (Input Monitoring or Accessibility), note what it asked for: the card says so if the pad cannot be read.

## App lock (Tools tab)

Needs a real Mac with Touch ID if you want to try the finger. Use an app you do not mind covering (Notes, Calculator, TextEdit),
and know the way out first: **Quit Island** is on the cover itself, and quitting Island from the island's menu also ends the lock.

- [ ] Click the lime **App lock** tile: the card asks for a password first (two boxes, "Save and turn on"). Try a three-letter one ("Use at least 4 characters"), two different ones ("not the same"), then a good one: the lock turns on (the switch in the header says On) and the card shows the empty list.
- [ ] **Add app** lists the running apps (not Finder, not Island) and **Other app…** opens a file chooser in front of the island. Add Notes: it shows with its icon and a small ✕. Adding an app you are using right now does NOT cover it at once.
- [ ] Switch to another app, then open Notes (click it, ⌘Tab or Spotlight): a dark cover appears over the screen Notes is on (the screen under Notes' window; other screens stay usable), with Notes' icon, "Notes is locked", a password box with the cursor in it, and the Touch ID prompt right away. Touch the sensor: Notes opens, in front. The Touch ID dialog's own "Use password" button leaves the password box.
- [ ] Type a wrong password: "That is not the password." and the cover stays. Five wrong ones make you wait (5 s, then longer). The right one opens Notes.
- [ ] Open Notes, go to another app, come back: it asks again (**Ask again: every time**). Change it to 1 minute: coming back within a minute does not ask, after more than a minute it does. "Only after the app quits": it asks again only after Notes is quit and opened again.
- [ ] **The ways out.** With the cover up: ⌘Tab to another app, click another app's Dock icon, or press ⌘⌥Esc: the cover goes at once, and Notes is hidden (come back to it from the Dock: it asks). Esc, or **Not now**: same, and you land in the app you were in before. **Use Mac password**: macOS asks for your login password (or Touch ID) and Notes opens. **Quit Island** quits Island; the cover goes with it and Notes opens freely.
- [ ] Force-quit Island (Activity Monitor) while the cover is up: the cover disappears and Notes is usable. Nothing is left frozen or hidden except what Not now hid.
- [ ] With the lock on, close the App lock card and open it again: it asks for the password (or Touch ID, or the Mac password) before showing anything. The header switch cannot be turned off, and apps cannot be removed, until then. After unlocking: remove Notes, change the password (the old one stops working), switch Touch ID off, switch the whole lock off, and on again.
- [ ] Quit Island, open Notes: no cover, no password. Open Island again with Notes in front: it is covered at once. Close the lid or lock the screen and come back: every locked app asks again.
- [ ] With Notes in full screen (its own Space), switch to it: the cover shows over it. Try two screens: the cover is on the screen with Notes' window, with the box there.
- [ ] Delete `~/Library/Application Support/Island/secrets/app-lock` while Island runs (or put rubbish in it): the lock stops covering anything (the card says to choose a password); Island does not hang.

## Tap gestures (Tools tab)

Taps are on from the start, with nothing assigned. These need a real trackpad and your fingers.

- [ ] Click the blue **Tap gestures** tile (it has its own popup and its own on/off switch, apart from Slide gestures): four cards (three fingers and four fingers, double tap and triple tap) each say "Not set". With the popup open, tap the pad with three fingers twice: the "Three fingers, double tap" card lights up (after a moment, because a triple tap is also possible) and is selected, and nothing else happens. Do the same for the other three.
- [ ] Choose **Take a screenshot** for the three-finger double tap, close the popup, and tap with three fingers twice: the screenshot tools open. A single three-finger tap, a two-finger tap, a four-finger tap, three-finger swipes and normal clicking do nothing.
- [ ] Tap and hold: choose an action for **Three fingers, tap and hold** (the third card on the top row), put three fingers down together and keep them still. After about a second the action runs while your fingers are still down, and only once however long you hold. Lifting early, moving the fingers, putting them down one after another, or using two or five fingers does nothing. Do the same with four fingers on the bottom row. With the popup open, a hold selects its card even if nothing is set for it.
- [ ] Give the triple tap another job: the double tap now waits a third of a second to see if a third tap comes, and a triple tap does only the triple tap's job.
- [ ] Each action, once: Take a screenshot (the screenshot tools open), Mission Control, Open an app (Choose an app… and pick one; it opens or comes to the front), Run a Shortcut (the list shows your Shortcuts; one with Set Focus turns Do Not Disturb on and off), Lock the screen, Start the screen saver, Turn off the display, Mute or unmute, Play or pause (with something playing).
- [ ] Full screen on or off: choose it for a tap (**Allow in Accessibility…** if the popup asks), close the popup, work in an app with a normal window (Safari, Finder, Notes) and make that tap: the app goes into full screen. The same tap again brings it back. Try it with the app already in full screen first, with Finder showing no window (it says there is no window), and in an app whose window has no green button (it says the window can't go full screen). Without the permission the indicator says so.
- [ ] Copy and Paste: the popup says to allow Island in Accessibility; allow it (System Settings ▸ Privacy & Security ▸ Accessibility; it may need allowing again after Island is updated). Select text, tap to copy, click in another place, tap to paste. Without the permission the indicator says so.
- [ ] If macOS's own "Look up & data detectors" is set to three-finger tap, the popup warns about it on the three-finger cards.
- [ ] Switch the Taps switch off: no tap does anything, and the choices are still there when it is switched on again. Quit and open Island: the choices are kept.
- [ ] Sliding along an edge and tapping do not get in each other's way (a slide never taps, a tap never holds the pointer).

## Agents (Tab)

The Agents tab follows Claude Code from the notch. The automated tests cover the logic; these are the things only a real Mac, a real Claude Code and a real screen show. Everything here talks to a real Claude Code, so read "Before you start" first.

### Before you start

- Use a **throwaway project** (an empty folder such as `/tmp/agents-try`) and a harmless request, for example "run `touch allowed.txt` with the Bash tool" (the first Allow test needs a prompt: if your own rules let it through without asking, use another command). **Never test Allow on a command that matters**: Allow really runs it. For the dangerous-looking commands below, press **Deny**, never Allow.
- **Do not press Connect in your real Island to try things out.** Connect in a real Island edits your real Claude Code settings (`~/.claude/settings.json`, or `CLAUDE_CONFIG_DIR/settings.json`). It makes a backup first, but from then until you press Disconnect **every Claude Code session on this Mac** goes through Island (`claude --settings <file>` does not redirect that write and does not limit which sessions use the hooks). Use a test copy instead:
  - **A test copy of Island**: quit your real Island, then `open -n build/Island.app --args --support-dir /tmp/island-test`. A test copy keeps its own data folder (keep the path short: its socket path has a length limit, and a too-long one makes the tab say "Agents are off") and its Connect writes to `/tmp/island-test/claude-test-settings.json`, never to `~/.claude/settings.json`. After pressing Connect there, start Claude Code with `cd /tmp/agents-try && claude --permission-mode default --settings /tmp/island-test/claude-test-settings.json` so only that session uses the hooks. (`--permission-mode default` matters: your own allow rules or a bypass mode would otherwise skip the prompt, and nothing would reach Island.)
  - Only if you really want to test your real file, press Connect in your real Island knowing the above, and press Disconnect when you are done.
- To go back to how things were: press **Disconnect** (it asks first) in the same Island you connected from. It removes only Island's own entries. The backup files (`settings.json.island-backup-<date>`, or `claude-test-settings.json.island-backup-<date>` in a test copy) stay beside the file until you delete them. For a test copy you can also simply quit it and delete `/tmp/island-test` and `/tmp/agents-try`.
- A banner shows on the closed island or over the open one: try the requests below with the island closed (hover-open **off** in Settings, so the first click is the real test) and again with it open.

### A test copy never touches your real settings

- [ ] Before you start the test copy, note `shasum ~/.claude/settings.json` and `ls ~/.claude` (look for any `settings.json.island-backup-*` files). Then, in the TEST COPY, open the Agents tab, press Connect, Cancel, Connect again, Add to Claude Code, then Disconnect and Remove. After each step the `shasum` is identical, no new backup appears in `~/.claude`, and the only files that change are `claude-test-settings.json` (and its backups) in `/tmp/island-test`. (This reads the real file's checksum and folder listing only; it does not change them.)

### The tab bar

- [ ] The tab bar shows **14 tabs** (Focus, Awake, Clipboard, Shelf, Stats, Camera, Calendar, Tasks, Base64 & Cron, Tools, GitHub, Teams, Browser and **Agents**, in your order), all inside the island with nothing cut off, and **every tab's button works**: click each one in turn and it opens its own tab. The buttons are 2 points narrower than before (28 instead of 30); that is on purpose.
- [ ] In Settings the Agents tab is in the tab list and can be switched off and on, and dragged to another place in the order, like the others.

### Connect and Disconnect

In this sub-section **"the file" is the test copy's `/tmp/island-test/claude-test-settings.json`** (see "Before you start"); none of these steps needs your real `~/.claude/settings.json`, so do not look for changes there or edit it.

- [ ] Before connecting, open the Agents tab: it says **Not connected** and has a **Connect Claude Code** card. Opening the tab changes nothing: the settings file's date (`ls -l`) is the same before and after.
- [ ] Press **Connect Claude Code**: a preview shows the helper's path (inside the app: `.../Island.app/Contents/MacOS/island-hook`), the socket path, and six hooks (PermissionRequest, PostToolUse, PostToolUseFailure, Stop, UserPromptSubmit, SessionEnd), and says a backup is made first. The file is still unchanged. **Cancel** closes it, and the file is still unchanged.
- [ ] Press Connect, then double-click **Add to Claude Code**: the file is written once (the second click of a double-click is ignored for a moment, it never writes twice or skips the preview). The header says **Connected** and the card is gone.
- [ ] Check the file: the six hooks are there, each command ends with `--managed-by-island`, the PermissionRequest one has `"timeout": 600`, the other five have `"async": true`. A backup `...island-backup-<date>` sits beside the file and `diff` shows it is the file as it was before, byte for byte (with no file before, there is no backup). The keys of the file are now in alphabetical order (a known side effect of how Island writes it).
- [ ] **Your own hooks stay.** Before connecting, put a hook of your own and some other setting in the file. After Connect they are still there, untouched; after Disconnect they are still there and only Island's six entries are gone.
- [ ] **Disconnect** (a small link at the right of the header) asks "Remove from Claude Code?" with **Remove** and **Cancel**. Cancel changes nothing. Remove takes out only the marked entries (a double-click does not skip the question), and the header says **Not connected** again.
- [ ] A settings file that is not valid JSON (put rubbish in it), or has a repeated key: Connect says in red that it will not change it, and the file is exactly as it was, with no backup made.
- [ ] Connect in the test copy, then move or rename that test copy and start it from there (with the same `--support-dir`). Do this on a copy made for it, never on `build/Island.app` itself: first `cp -R build/Island.app /tmp/Island-copy.app`, run that copy (`open -n /tmp/Island-copy.app --args --support-dir /tmp/island-test`) and Connect in it, quit it, then rename it (for example to `/tmp/Island-moved.app`) and open it from there with the same `--support-dir`: the tab says **Needs repair** and the button says **Repair**; pressing it (and confirming) makes **Connected** again.
- [ ] In a COPY of the app (never your real one) delete `Contents/MacOS/island-hook` and start that copy with `--support-dir`: the tab says Island's helper is missing, and the Connect button is off.
- [ ] **Settings file location** (the Connect preview shows only the helper's and the socket's paths, not the settings file, so the place can only be seen after a Connect). Safe recipe: quit every Island, then start a REAL build from a terminal with a throwaway folder, `CLAUDE_CONFIG_DIR=/tmp/cfg /path/to/Island.app/Contents/MacOS/Island`, press Connect and look in `/tmp/cfg`: `settings.json` is there (and a backup if there was a file). Claude Code itself then also reads that folder, so use it with `CLAUDE_CONFIG_DIR=/tmp/cfg claude` only. A test copy ignores `CLAUDE_CONFIG_DIR` and always uses its own `claude-test-settings.json`. The other half (an Island opened from Finder or at login does not see `CLAUDE_CONFIG_DIR` and uses `~/.claude/settings.json`) **cannot be checked safely** without writing to your real file: it is read from the code only. Do not press Connect on a real Island to try it.

### A real Allow and Deny

- [ ] With Island connected, ask Claude Code to run a command that needs a yes. A banner drops under the notch with a coloured bar, the session's **name** and folder, the tool (Bash), the command, **Allow** and **Deny**. The Agents tab shows the same request (newest first, with the session's name) and the tab has a badge with the number waiting.
- [ ] Click **Allow**: the command runs in the terminal with no prompt, the banner goes, the card leaves the tab, the badge goes.
- [ ] A new request, click **Deny**: Claude Code tells you the command was denied ("Denied from Island"), the command did not run (check the file is not there), the banner and card go.
- [ ] **The first click reaches the button** (hover-open off, island closed): the first click on Allow (or Deny) works, with no earlier click needed to "wake" the banner. Try it on both buttons.
- [ ] **With hover-open on**, move the pointer onto Allow from outside: the island opens and the banner's place shifts by about 12 points. A click within about 0.7 seconds of that does nothing (it is ignored on purpose); a click after that works.
- [ ] Nothing is allowed by the keyboard: with a request showing, press Return, Space and Tab: nothing is answered. Allow has no shortcut and is not the default button.
- [ ] Right-click on the banner's background: the same menu as the island's gives Settings and Quit. A plain click on a request banner's background does nothing (it opens nothing and answers nothing). The small **X** puts the banner away, and the request stays in the tab and in the badge.
- [ ] **Allow pressed twice quickly** (a double-click) answers once; the second click does nothing and does not answer the next request if one has just come.

### Answering in the terminal

- [ ] Ask for a command, and answer **No** (or press Esc) in the terminal: Island's banner and card go **at once**.
- [ ] Ask for a command, and answer **Yes** in the terminal instead: Island's card stays until the command finishes, then goes (known limit: Claude Code does not tell Island you answered Yes). Try it with something that takes a while (`sleep 20`): the card stays about 20 seconds after the Yes. Pressing Allow on that old card afterwards does nothing and breaks nothing.
- [ ] **A late click after a terminal Yes.** Say **Yes** in the terminal to a long-running command (`sleep 20`) while Island's card is still up, then click **Allow** or **Deny** on that card before the command ends: nothing bad happens (the card goes; Claude Code ignores the late answer, the command is not run twice or stopped, and the terminal asks nothing more).
- [ ] Ask for a command that will fail (for example `ls /no/such/folder`), and answer **Yes** in the terminal: the command fails, and Island's card clears (a failed command clears it as a finished one does).
- [ ] A new prompt typed in that session (or the end of its turn) clears the old cards of that session too.

### Questions

- [ ] Ask Claude Code to ask you a multiple-choice question with one part and one choice (for example "ask me, with your question tool, whether I prefer red or blue"). The banner shows the question and **one button per option**, never Allow or Deny. Click an option: Claude Code carries on with that answer and the terminal does not ask again. The same buttons are in the Agents tab.
- [ ] A question with several parts, or one that lets you pick several answers: the banner and the tab show only the question and the words "Answer this one in the terminal.", with no option buttons and no Allow or Deny.
- [ ] A Claude Code running inside **tmux** (or over ssh), where Island cannot know which app to bring forward: its cards have the same buttons as any other. A finished banner for it still appears, but clicking it does nothing.

### Two sessions, and several requests

- [ ] Start two sessions in two different folders and make both ask, one right after the other. The first banner stays and says "+1 waiting"; when it goes the second one gets its turn. The tab lists both, newest first, each with its own session name and folder, the badge says 2, and the banners of the two sessions usually have different coloured bars (there are 8 colours, so two sessions can share one). Answering one answers **only that session** (the other is still waiting in its terminal); there is no way to answer the wrong one.
- [ ] Right after the first request is answered (or a new one arrives), a click on the buttons within about 0.7 seconds does nothing; the next click works.
- [ ] One session making two requests at once (ask for two commands in parallel): two cards, each with its own buttons; answering one does not answer or clear the other.
- [ ] The session's name is its title (`/rename` or `--name`, else the automatic title), else the name of its folder. Rename a session and make a new request: the new name shows.

### How long a banner stays

- [ ] Do not answer: the banner leaves after about **30 seconds** (a calendar alert leaves after 10). The request is **still in the Agents tab** and counted in the tab's badge, and answering it there still works.
- [ ] **Rest the pointer on a banner for over 30 seconds**: it stays. About 30 seconds after the pointer leaves, it goes.
- [ ] A request nobody answers for **about 10 minutes** disappears from Island and the terminal prompt appears (do this one once, with a book in your hand).

### The finished banner

- [ ] Ask for something that takes at least 20 seconds (for example "run `sleep 25` and then say done"), then switch to **another app** (not the terminal) before it ends: a banner with a **green tick** and "<session name> finished" appears for about 10 seconds, and the tab lists it under "Recently finished".
- [ ] **Click the finished banner**: the terminal (or editor) of that session comes to the front, once; the banner goes. Clicking its row in the tab does the same.
- [ ] No finished banner when the session's own terminal is the app in front when the turn ends, and none for a quick reply (under about 20 seconds). A turn that ends while background work is still running is not announced as finished.
- [ ] While a request is waiting, a finished banner shows "+N waiting", so it is not read as more finished turns.

### The calendar alert comes first

- [ ] **A real event alert, then a request.** Make a calendar event that starts about 10 minutes and 30 seconds from now: its alert appears about 30 seconds later and stays 10 seconds. The request must arrive **while the alert is on screen** (send Claude Code a request that needs a yes at about 5 seconds after the alert appears; if you send it earlier, the banner simply comes first, which is the other test below). Expected: the alert is seen first and not covered; the agent banner appears when the alert has gone (up to about 10 seconds). The request is in the tab and its badge meanwhile, not lost.
- [ ] **The sample alert.** Start the test copy with `--debug-alert`: a sample alert appears that **stays until you click it** (it has no 10 second end). Send a request while it shows. Expected: the agent banner waits until you click the sample alert, or about 2 minutes (it tries every 2 seconds, 60 times, and then shows anyway); the request is in the tab meanwhile.
- [ ] The other way round: with an agent banner up, an event alert that comes due waits for the banner to go, then shows.
- [ ] Mission Control open when a request arrives: the banner waits until it is closed.

### Long and odd commands

- [ ] Ask Claude Code to run a command of a dozen lines. In the banner the command is in a box **four lines tall**, with a scroll bar, and under it **"Scroll for N more lines"**. The mouse wheel scrolls inside the box (try it with the island closed and open, and in the tab, where the box grows to six lines). A command that fits in the box has no note.
- [ ] A command of `ls`, then about **80 blank lines**, then another command (for example `echo second`): the box shows `ls`, then one marker line (like "⋮ 80 blank lines ⋮") instead of the blank lines, then `echo second`; the second command can be read. To see what the marker is for, repeat it with a second command that looks dangerous but is inert, such as `rm -rf /tmp/agents-try/does-not-exist`, and press **Deny**: it must be visible, never hidden behind the blank lines. Never use a real dangerous command (such as `rm -rf ~`) for this: if Allow were pressed by mistake it would run.
- [ ] A command such as `echo ok`, then **about 200 spaces**, then `; echo second`: the box says "Scroll for N more lines" (N is more than 0) and scrolling the box reveals `; echo second`. A very long run of spaces never makes the box look like the whole command when it is not.
- [ ] **A long unbroken run with something glued after it** (letters joined by an invisible combining grapheme joiner, U+034F, which the text system will not break on its own). To make one: `python3 -c "print('Run exactly this with Bash: echo ok ' + 'x\u034f' * 200 + ';echo second')" | pbcopy` and paste it to Claude Code. The run **wraps onto several lines inside the box** (nothing runs off or is cut at the box's right edge), the box says **"Scroll for N more lines"**, and scrolling the box shows `;echo second` at the end. The same in the tab's row. Press **Deny**.
- [ ] A command of about **5,000 characters** (to make one: `python3 -c "print('Run exactly this with Bash: echo ' + 'a'*5000)" | pbcopy` and paste it to Claude Code): there is **no Allow button**, in its place the words "Too long to review here. Deny it, or decide in the terminal.", and under the box "+N more characters". **Deny** works (the command does not run). A command of up to 4,000 characters still has Allow.
- [ ] A session name with odd text in it (a very long name, or one with a line break or right-to-left letters, set with `/rename`): the banner never grows past its frame and the name is cut in one line.

### Island goes away

- [ ] With a request showing, **quit Island** from its menu: Claude Code's own prompt appears in the terminal at once and works. Do it again but with `kill -9` on the TEST COPY, by its process id (find it with `pgrep -fl -- '--support-dir /tmp/island-test'`, then `kill -9 <that number>`; never `pkill Island` or `killall Island`, which would also kill your real Island): same result.
- [ ] With Island not running at all, ask for a command: Claude Code asks in the terminal as usual, with no wait and no error.
- [ ] **Move the test copy** (rename it) or **delete the test copy** while it is connected (never your real app, and never `build/Island.app` itself): first `cp -R build/Island.app /tmp/Island-copy.app` and run THAT copy (`open -n /tmp/Island-copy.app --args --support-dir /tmp/island-test`), Connect in it and quit it, then rename or delete `/tmp/Island-copy.app`, then make Claude Code ask: it carries on with its terminal prompt, and prints no error that stops it. (The hook "fails open": a missing helper never blocks the agent.) Open Island from its new place: the tab says Needs repair until you press Repair.
- [ ] Island started a moment after Claude Code asked: that request is not shown (Island never saw it) and the terminal prompt is the place to answer. Later requests are shown.

### Runs that show nothing

- [ ] `claude -p "run echo hi with Bash"` (add the same `--settings` file) while Island is connected: **no banner and no card**; the run goes on as it would without Island. Runs started with `claude -p` are ignored.

### On other screens

- [ ] With **two displays**: the banner shows on the island's own display, in the right place under the notch, not cut off, not on the other display.
- [ ] On a Mac **without a notch** (or an external display only; on a Mac with a notch, start Island with `--simulate-no-notch` to see that layout): check that the banner shows where the island is (at the top, under the menu bar), is not cut off at the top or the sides, and every button works.
- [ ] A very long command, a long session name and three options at the same time: nothing is cut at the edges of the banner and its buttons are all reachable.

### Keyboard

- [ ] With **Full Keyboard Access** on (System Settings > Keyboard), Tab does **not** reach the Agents tab's or the banner's buttons (Deny, Connect, Remove, Disconnect, the options, the finished rows). This is known and on purpose: Allow is for the pointer only; to answer without the pointer, use the terminal. Report it if you want it changed.

## Voice assistant

Off until you switch it on. These need a microphone, iTerm, your own voice and the macOS permission prompts, so none of them is
covered by the automated tests. Use a built app (`build/Island.app`): the permission prompts show the app's own texts.

### Before you start

- [ ] Settings › Voice assistant: the section has the switch **Double-tap Control to talk**, a line saying it needs the
  Microphone, Speech Recognition, Input Monitoring and permission to control iTerm, and **Folder for new Claude sessions**
  ("None chosen") with **Choose…**. Choose… opens a chooser that only picks folders; pick a project folder and the row shows its
  path. Cancel in the chooser leaves the row as it was. Quit and reopen: the folder is kept.
- [ ] iTerm is installed (`/Applications/iTerm.app`).

### Permissions

- [ ] Switch it on the first time: macOS asks for **Input Monitoring**, and the island shows "Island may not watch the Control
  key yet…" for about 10 seconds (once, not again every few seconds). Allow Island in System Settings › Privacy & Security ›
  Input Monitoring.
- [ ] **That notice is only information.** While it shows: pointing at the island still opens it (the notice stays behind the
  open island and shows again if the island closes within its 10 seconds); a calendar alert or an agent's request that comes
  due shows over it at once, not after it; with hover-open off, one click on the notice puts it away (it does not open the
  island). When Input Monitoring is allowed and Island notices (within about 5 seconds), the notice goes at once.
- [ ] **Does Island need to be reopened after allowing Input Monitoring?** (Not known yet.) After allowing it, wait about 5
  seconds without reopening Island (Island tries again every 5 seconds, and when its Settings window is clicked), then
  double-tap Control. Write down whether listening starts. If it does not, quit and reopen Island and try again, and write that
  down too.
- [ ] The first double-tap asks for the **Microphone**, then for **Speech Recognition**, each with Island's text ("listens only
  while you see it listening…"). Say no to one of them: the banner says which one and where to allow it, and nothing runs.
  Allow it again in System Settings.
- [ ] The first request that goes to Claude asks for permission to **control iTerm** (Automation), with Island's text. Say no
  once: the banner says Island may not control iTerm, and nothing runs in its place. Allow it in System Settings › Privacy &
  Security › Automation.
- [ ] Switch voice off in Settings while the island is listening: the banner goes and the orange microphone dot goes at once.
  With voice off, a double-tap does nothing.

### The Control key

- [ ] Ctrl+C in a terminal, Ctrl+click in Finder, Ctrl+A and Ctrl+E in a text field, and Control held with Shift, Option or
  Command: each works in that app exactly as before and never starts listening.
- [ ] One Control press does nothing; two quick taps start listening; a second tap that comes slowly (more than about 0.4
  seconds after the first) does not, and neither does Control held down.

### Speech

- [ ] Speak in your accent: "open Safari", "open youtube", "search YouTube for lo-fi". The words appear as you speak, and
  about 1.5 seconds after you stop, the check step shows what was heard.
- [ ] **Languages.** Speech is recognised on the Mac only. On the Mac this was built on, only English can be (en-US, en-IN and a
  few other English variants); Hindi and Gujarati cannot. Say a sentence that mixes Hindi or Gujarati with English and write down
  what it heard. Using Hindi needs your decision (an on-device Hindi model from Apple, if one can be installed, or allowing
  Apple's server recognition, which Island does not do now).
- [ ] The orange microphone dot in the menu bar is on only while the island says Listening. It goes on Send, Cancel, Esc, after
  the pause, after 60 seconds of talking, and when Island quits.

### The check step

- [ ] Return sends at once, Esc cancels. With TextEdit in front and a document open, double-tap and speak: Return or Esc during
  the check step does **not** reach TextEdit (no new line, nothing changed in the document).
- [ ] After Esc or Cancel, **the keyboard is back in TextEdit**: you can type at once without clicking.
- [ ] Return held down as the check step appears, or pressed in its first moment, does not send. Nothing runs before the
  countdown ends or you send it.
- [ ] **The check step takes the keyboard for its 3 seconds.** Keep typing in TextEdit while it shows: what you type in those
  seconds does not arrive in TextEdit (Island has the keyboard so Return and Esc are its own). After Esc or Cancel the keyboard is
  back in TextEdit; after a send, the app that was opened (or iTerm) is in front.

### Quick lane

- [ ] "Open Safari": Safari opens, the banner says "Opened Safari", and **Safari stays in front** (Island does not bring the
  app you were in back over it).
- [ ] "Open youtube": youtube.com opens in your default browser, and the banner names that browser.

### Claude lane

- [ ] A long request such as "open iTerm and start a new Claude session then check Jira": a new iTerm window opens **in front**,
  one line is typed into it, and `claude` starts with your words as its first prompt (the whole request, not just "open
  iTerm"). The banner ticks "Opening iTerm", "Starting Claude" and "Prompt sent" one after another, and says "Sent to Claude in
  iTerm" only after that.
- [ ] **The folder is used**: the Claude session runs in the folder chosen in Settings (ask it "what folder are you in?").
- [ ] **A new folder's trust prompt.** (Not known yet.) Choose a folder Claude Code has never opened, then speak a request.
  Write down what happens: does Claude Code first ask whether you trust the folder, and after you say yes, does it still take
  your words as its first prompt, or are they lost? The banner may already say "Prompt sent" while Claude waits behind that
  question.
- [ ] **A hostile phrase arrives only as text.** Say "open iterm; rm -rf" (with nothing after `rm -rf` it would remove nothing even
  if it ran). Claude's first prompt shows the words as text, and nothing was run in the shell (look at iTerm's scrollback and the
  shell history: only Island's one line is there).
- [ ] After a few requests, `ls ~/Library/Application\ Support/Island/voice/prompts` shows nothing: the file with your words is
  gone each time. (One left by a crash is removed the next time Island starts, once it is a minute old.)
- [ ] With no folder chosen, a request for Claude says to choose one in Settings, and nothing runs.
- [ ] **`claude` not found by iTerm's shell.** Make `claude` unreachable for a moment: find its link with `command -v claude`,
  rename or move it (for example add `.off` to its name), and put it back right after this check. Speak a request: iTerm
  opens and the line is typed, but nothing else runs in it (no "command not found" for claude, no change of folder). After about
  10 seconds the banner says "Claude did not start in iTerm within 10 s. Is claude on its shell's PATH? Nothing was sent…", with
  "Starting Claude" crossed out and no "Prompt sent", and `ls ~/Library/Application\ Support/Island/voice/prompts` is empty.
- [ ] **fish is not supported** as iTerm's default shell (it cannot read the `x=$(...)` line). With a fish profile, a request
  runs nothing in iTerm and the same "did not start within 10 s" banner appears. zsh, bash and sh work.
- [ ] Before Claude Code is connected in the Agents tab, the first "Sent to Claude in iTerm" adds a note offering Connect, once.

## Settings

- [ ] Hover-open off: the island then needs a click. The close delay changes how fast it closes.
- [ ] Sliders: the sound volume (Focus), the overall and per-app volumes (Stats), the player's progress bar and "Close delay" (Settings) are all the same system slider with the glass knob. Dragging the player's bar moves the time shown, and the song jumps when you let go.
- [ ] Tabs: grab a row by its handle (or its name) and drag it over the others: the rows slide, and the tab bar and the swipe follow the new order at once. Quit and reopen: the order is kept. "Reset to the default order" puts it back.
- [ ] Tabs: switch a tab off: it leaves the tab bar and the swipe, and its row dims. If it was the open tab, the island shows the first tab that is on. Switch it on again: it is back where it was in the order. Quit and reopen: the switches are kept.
- [ ] Tabs: switch tabs off until one is left: that last switch cannot be turned off.
- [ ] Tabs: with Shelf off, dragging a file toward the notch does not open the island. With GitHub off, clicking a pull request link in a Teams message opens it in the browser.
- [ ] "Open Island when I log in" shows up in System Settings ▸ General ▸ Login Items (it may need approving there, and works best from /Applications).

## Packaging

- [ ] `scripts/make-dmg.sh` produces `build/Island.dmg`; opening it shows Island and an Applications shortcut.
- [ ] Drag Island into Applications, open it from there, and check the items above that depend on permissions again.
