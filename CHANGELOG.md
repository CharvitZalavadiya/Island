# Changelog

## 1.7.3

- **Widgets: the Tasks card lists every task that is left**, not just the first few (when you allow titles on the lock screen).
  A very long list scrolls inside the card so the cards never run off the screen.
- **Widgets: the window follows its cards more reliably.** When a card grows (a long task list, lyrics opening) the window now
  always puts itself back in its place, even when the size settles a moment late.

## 1.7.2

- **Widgets on the lock screen (Tools → Widgets).** Cards now show over the Mac's lock screen: *Now playing* (with play, pause,
  skip and a *Lyrics* button), *Keep awake* (time left and a *Turn off* button), *Focus timer*, and, if you switch them on,
  *Next event*, *Tasks* and *System*. They are on by default with Now playing, Keep awake and Focus timer, and a card only
  appears when it has something to show.
- **Your own order and place.** Drag the cards in the settings list to put them in the order you want, and pick one of nine places
  (top, middle or bottom; left, center or right) on a small 3×3 grid. *Preview* shows the cards for a few seconds on the desktop.
- **Lyrics are opt-in.** *Lyrics* looks the song up on lrclib.net, so it sends the title, artist, album and length of the playing
  track; it is off until you switch it on. Event and task titles stay hidden on the lock screen unless you allow them.
- **An island on every display.** With an external display connected, each display now has its own island at its top center,
  and each works on its own: move the pointer there and it opens, and it closes on its own, with its own pin, Max and focus mode.
  What it shows is the same everywhere (the playing track, the timer, banners and the tab that is open). Plug a display in and it
  gets its island, unplug it and the island goes. *Settings → Island → Show on every display* (on by default) turns it off, and
  then only the Mac's own display has one. The Mac's own display always keeps its island.

## 1.7.1

- **A much smaller download:** the disk image is about 4.9 MB instead of 10.9 MB. The app no longer carries the names of its own
  internal functions (about two thirds of the file, used only by debuggers and crash reports), and the image is packed more
  tightly. The program itself is unchanged, byte for byte, and nothing works differently.

## 1.7.0

- **App lock: lock websites.** In *Tools → App lock*, a new *Locked websites* list takes a site's address (`youtube.com`, or a
  whole address). It locks that site and every page under it (`youtube.com` covers `www.youtube.com/watch?v=…`, `m.youtube.com`
  and the rest, but not `notyoutube.com`). In Island's Web tab a card replaces the page, and any sound it was playing is paused.
  In **Brave, Chrome, Edge, Arc, Vivaldi, Opera and Safari** Island reads the address of the front tab (only while that browser is
  in front) and puts the usual cover over its window, so a site is locked in your own browser too. macOS asks once whether Island
  may control the browser (Privacy & Security → Automation); until you allow it the settings say that websites are not locked
  there yet. **Firefox cannot be read**, so websites cannot be locked in it. A website open in Island and in another browser is one
  lock with one clock.
- **App lock: each app and website has its own time before it asks again.** A menu beside each entry offers every time, 1, 5, 15,
  30 or 60 minutes, *Other…* (your own number of minutes, up to a day) or only until the app (or Island) quits. New entries start at
  one minute; apps locked before this keep the single *Ask again* setting they had until you change them, and that menu is gone.
  A website counts as away when it is not on screen (another tab or app, or the island closed).
- **App lock: a simpler card.** The lock card now has only the password box, *Open* and Touch ID. *Use Mac password*, *Not now*,
  *Quit Island* and the small print are gone; Esc still takes an app's cover away, and so does going to another app. Settings can
  still be unlocked with the Mac's own password. In Max and focus mode the App lock settings now use the whole popup instead of
  a clipped strip.
- **GitHub tab: merge.** A **Merge** button after *Approve* in the review panel. It takes two presses (*Merge anyway?* when the
  checks are not passing), merges the commit you looked at, and is off for drafts and conflicts; GitHub's own reason is shown if it
  refuses. A merge commit is the default; a small menu offers squash and rebase where the repository allows them.
- **GitHub tab: the discussion in Max and focus mode.** Under the description, the reviews (approved, changes requested, with their
  words), the comments and the comments on code are listed oldest first. The usual island is unchanged.
- **Web tab.** The address bar no longer keeps the keyboard (the blinking cursor stays away unless you press **+**, or Home, and it
  lets go after Return or Escape). The buttons are reordered: Home takes the bookmark's place; **+**, the bookmark star, *Open in
  your own browser* and the menu follow the address bar.

## 1.6.0

- **A banner for an agent's request chimes once** ("Ping") when it comes up, so you notice it; a finished turn stays quiet.
  Hovering an agent banner only holds its countdown, so you have time to read and answer: it no longer opens the whole island
  over the question.
- **Agents tab: answer Claude Code from the notch.** A new *Agents* tab (the fourteenth) follows Claude Code. When it needs your
  permission to run something, a banner drops under the notch with the session's name and **Allow** and **Deny**; when it asks you
  a question with one part and one choice, each option is a button and clicking one answers it; and when a long task (at least 20
  seconds, in an app you are not looking at) finishes, a banner with a green tick appears for 10 seconds, and clicking it brings
  that session's terminal forward. A permission or question banner stays about 30 seconds (it waits while the pointer is on it).
  Everything that is still waiting is kept in the Agents tab, newest first, with the session's name on every card (its title, else
  the folder's name) and the same buttons. An agent banner never covers a calendar alert: if one is on screen when a request
  arrives, the banner waits for it (the request is already in the tab). The tab bar's buttons are now 2 points narrower (28
  instead of 30) to make room for the new tab.
- **Agents: nothing is turned on by itself, nothing is approved without a click, and it fails open.** **Connect Claude Code** in
  the tab first shows exactly what it will add to Claude Code's settings, makes a backup of the file, and writes only after a
  second click; every entry it adds is marked, **Disconnect** (it asks first) removes only those and never your own hooks, and a
  settings file that does not parse is never overwritten. A copy of Island started with `--support-dir` uses a settings file of
  its own in that folder instead of the real one. The small helper program Claude Code runs (inside the app) talks to a socket
  that only your user can open (Island checks who is calling on every connection), and an answer goes only to the session that
  asked. If Island is not running, quits or crashes, or the helper is missing, Claude Code asks in the terminal as it always did.
  **Allow** is a deliberate click: it has no keyboard shortcut and is not the default button, and it ignores clicks for a moment
  after anything on the card changes or a new request arrives, so a double-click cannot answer the next one. A command is shown in
  a scrollable box (four lines tall in the banner, up to six in the tab) with a "Scroll for N more lines" note, and runs of three
  or more blank lines are shown as one marker line so a command cannot hide behind them. **Allow is not offered for a command over
  4,000 characters** (the box then shows the first 4,000 and says how many more there are; Deny remains). A request that nobody
  answers is given up after about 10 minutes and the terminal prompt appears.
- **Agents: limits for now.** Only Claude Code is supported. If you answer **Yes** in the terminal, Island's card stays until the
  command finishes (Claude Code does not tell Island you answered); **No** and Esc clear it at once. Runs started with `claude -p`
  show nothing. Only a question with one part and one choice can be answered from the notch; any other question shows only a note
  to answer it in the terminal. The settings location follows `CLAUDE_CONFIG_DIR` only when Island is started from a terminal (an
  Island opened from Finder or at login does not see it), and only when it is an absolute path; Island writes the settings file
  with its keys in alphabetical order. For a file edit (the Edit and Write tools) the whole tool input is shown, file contents
  included, so Allow is offered only when that is under 4,000 characters. Claude Code (2.1.323) briefly draws its own permission
  or question dialog, for about a tenth of a second, before Island's answer closes it.

## 1.5.0

- **App lock (Tools tab).** Choose apps that must ask for Touch ID or a password every time they are opened: a new *App lock*
  tile in the Tools tab opens its settings (the tool's colour is lime). Choose a password (at least four characters; only a salted,
  slow hash of it is kept, in Island's private data folder, never the password itself), turn the lock on, and add apps from
  the list of those running or with *Other app…*. When a locked app comes to the front, a cover appears over the screen it is on
  (over every screen if Island cannot tell which), asking for Touch ID at once and offering a password box; the right one opens the
  app. *Ask again* chooses how soon it asks once you have left the app: every time, after 1, 5 or 15 minutes away, or only
  after the app quits; the Mac sleeping or locking always makes every app ask again. Changing anything in the settings while the
  lock is on needs Touch ID or the password first, and asks again each time the settings are closed; after five wrong tries it
  makes you wait (5, then 10, 20, 40 and at most 80 seconds).
  **It can never lock you out.** The lock is only that cover, a window Island owns: if Island quits or crashes, it is gone at
  once and every app opens freely. Island never freezes, quits or changes a locked app, and nothing keeps running after Island.
  The cover is there only while the locked app is in front: going to any other app (⌘Tab, the Dock, Force Quit), pressing Esc,
  *Not now* (which hides the app, like ⌘H), or the app quitting takes it away, and it stays below the Dock and the menu bar.
  It has its own **Quit Island** button, the Mac's own login password always works (*Use Mac password*, also the way to
  reset a forgotten lock password), and if the password file is missing or damaged the lock simply does nothing.
  What it is not: a security boundary. It only covers an app when it comes to the front, so a locked app's window already
  open beside another app stays visible until you click it; the app may show for a split second before the cover; and anyone
  who can quit Island can open every app. Finder and Island itself cannot be locked.
- **Keyboard light on the trackpad's top edge.** Sliding one finger along the top edge of the trackpad now changes the
  brightness of the keyboard's backlight (right is brighter, left is dimmer), with the same small indicator under the notch as the
  volume. It is a new choice for every edge in *Slide gestures* (*Keyboard*, beside *Volume*, *Brightness* and *Skip*), and the top
  edge starts as the keyboard light; Skip, which the top edge used to start as, is still a choice for any edge. Anyone who had
  chosen an action for an edge keeps it, so to get the keyboard light on a top edge you set to Skip, pick *Keyboard* there once.
  The five choices are laid out three to a row so none of their names is cut short. It needs a Mac with a backlit keyboard (the
  indicator says so if there is none), and uses a private macOS library, like the screen brightness does. The app only listens
  to the music player while an edge is set to Skip, so by default it no longer does.

## 1.4.0

- **The changed files of a pull request, in Max and focus mode.** Open a pull request for review in the GitHub tab and, when the
  island is big, the files it changes are shown beside the review as on GitHub's *Files changed* tab: a list of the files
  (added, modified, deleted, renamed, with their +/− counts), and under it every file's changes one below another with the line
  numbers before and after, additions in green and removals in red, hunk headers, and the file's name bar staying at the top
  while it scrolls. A click on a file goes to it, a click on its name bar folds it, and *Fold all* folds them all. A renamed
  file shows its old and new name; a binary or very large file says that GitHub does not send its changes. The usual small
  island is unchanged (with a hint where to see the files), and nothing is asked of GitHub for them there. A box above the
  file list filters by name: type part of a file's name or folder (several words must all match, capitals do not matter, a
  renamed file also matches by its old name) and only those files stay in the list and below it; clearing the box, or its
  cross, shows every file again.
- **Finding the branch to open a pull request from.** The branch list was loaded once, when you chose the repository, so a
  branch pushed afterwards was not in it, and it came alphabetically, so a fresh one sat somewhere in the middle (and a
  repository with more than 500 branches lost everything after some letter). Now the *merge from* and *into* lists open with
  the 20 most recently pushed branches (newest first, with how long ago each was pushed, and the default branch always
  there), looked at again each time you open the list so one pushed a moment ago is in it. Any other branch is found by
  typing: after a one-second pause in the typing, GitHub is asked for the branches whose names contain what you typed (any
  capitals), so every branch is reachable without loading them all. When the list or the search cannot be loaded it says so
  and offers *Try again*, instead of "no other branches".

## 1.3.1

- **Tap and hold** (Tools tab, *Tap gestures*). Besides the double and triple taps, three fingers or four fingers put down
  together and held still for a second and a half can now do something of their own: each row of cards has a third card,
  *Tap and hold*, and you choose what it does from the same list of actions (copy, paste, screenshot, open an app, run a
  Shortcut, lock the screen and so on). The action runs as soon as the time is up, while your fingers are still down, so you
  can lift them then. Fingers that move, land one after another, or lift early do not count.

## 1.3.0

- **Trackpad edge gestures** (Tools tab). Slide one finger along an edge of the trackpad to change the volume or the
  brightness, or to skip through what is playing: the right edge does volume, the left edge brightness and the top edge
  skipping, to start with. Click the new *Slide gestures* tool to choose what each edge does (or switch it off), turn its
  direction round, and set how wide the edge is and how far a slide goes. It is on from the start (switch it off in the
  same place), and the pointer stays where it was while you slide. *Experimental: it reads the trackpad through a macOS library that is not
  public, so a future macOS may stop it working.*

- **Tap gestures** (Tools tab, a tool of its own beside *Slide gestures*, with its own colour). Tap the trackpad with three or four fingers,
  twice or three times, and Island does what you chose for that tap: copy, paste, take a screenshot, open Mission
  Control, open an app you pick, run one of your Shortcuts (a Shortcut with *Set Focus* turns Do Not Disturb on or off), lock
  the screen, start the screen saver, turn off the display, mute, or play and pause. Taps are on from the start but nothing is
  assigned until you choose. Each tool opens its settings in the same kind of popup over the tab. Copy and paste press the keys for you, so macOS asks you once to allow Island in *Accessibility*.
  If macOS itself looks a word up when three fingers tap, turn that off in System Settings ▸ Trackpad, or both will happen.

## 1.2.0

- **The system slider everywhere.** The volume bars in the Stats tab and the progress bar in the player were drawn by hand;
  they are now the same macOS slider as the one in Settings, and the sound volume on the Focus tab is no longer forced to
  its small size, so they all get the system's glass knob.
- **Choose your tabs.** In Settings, each tab now has a switch: switch off the ones you do not use and they leave the island,
  switch them on again whenever you like (all are on to start with, and at least one stays on). The up and down buttons are
  gone: grab a row by its handle and drag it where you want it. A file dragged toward the notch only opens the island while
  the Shelf tab is on, and a pull request link in Teams opens in your browser while the GitHub tab is off.
- **A new app icon.** A light glass square with the open island hanging from the top: six tiles for Tasks, GitHub, Teams,
  Calendar, Player and Browser, and a progress bar. It replaces the dark square with the ghost.
- **No more Keychain password prompts.** Opening the Tasks, GitHub or Teams tab could make macOS ask for your Mac password
  (and would have after every update). Island now keeps its tokens in files only your account can read, in its own data
  folder, and never touches the Keychain. *You will need to connect GitHub, Todoist and Teams once more.* The README says what
  this trades away.

## 1.1.0

- **Updates from inside Island.** Settings has an *Updates* section: *Check for updates* looks on GitHub, shows what is new,
  and *Install and restart* downloads the new version, checks it, replaces the app and opens it again. No more deleting the
  app and downloading the disk image by hand. Island also looks about once a day by itself (it can be switched off), and the
  gear menu says when one is waiting.
- The version now comes from one place (`Sources/IslandCore/Version.swift`), and a new release is built and published
  automatically when changes are merged into `main`.

## 1.0.0

The first public release.

- A notch-based island with 13 tabs: Focus, Awake, Clipboard, Shelf, Stats, Camera, Calendar, Tasks, GitHub, Teams
  (experimental), Base64 & Cron, Tools and Browser.
- A browser in the island: tabs down the side or along the top, bookmarks, ad blocking including YouTube, tabs that go to
  sleep to save memory, and **Max** mode (the island on most of the screen).
- GitHub: open pull requests, see your own and the ones waiting for your review, search any repository, and review (approve,
  request changes, comment) right from the island.
- An **artificial notch** on Macs and screens that have none, so Island works on every Mac, not only those with a notch.
- Runs on macOS 14.2 or later; built for Apple Silicon and Intel.
