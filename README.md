# KeepaPage – KOReader Plugin

Syncs reading position, highlights, notes, and reading statistics between [KOReader](https://koreader.rocks), the KeepaPage web reader, and your other devices.

- **Zero setup** if KOReader already has the HTTPS KeepaPage OPDS catalog: the plugin signs in automatically using that account.
- **Manual sync by default**: **Sync KeepaPage** and the **KeepaPage** menu are pinned at the top of the Tools tab (one tap to sync immediately), or assign a quick sync gesture (double tap / hold a corner) under **Settings › Taps and gestures › KeepaPage sync gesture** or **KeepaPage › Quick sync gesture**. Network requests run in the background. Manual sync shows a non-modal message. You can separately enable auto-fetch on book open / wake / Wi-Fi reconnect and auto-upload on book close and after waking. An optional upload runs after 10 seconds without a page turn, only while connected. It is off by default and cancelled on suspend or close. Positions read offline or not synced yet are kept, with the time you read them, until the next sync.
- Every jump reports where the position came from (chapter, web, or device) and can be undone. The latest reading wins, wherever it happened. During a manual sync, if you read both here and elsewhere since the last sync, or turned pages while waiting for a result, the plugin asks before jumping. Automatic sync defers a jump if you moved while waiting. If the synced chapter is not in the file on this device, it stays on the page and suggests downloading the book again.
- Two-way sync for highlights (color and style) and notes with the website (KOReader 2024.04 or newer, reflowable books downloaded from KeepaPage).
- **Reading statistics** right on your e-reader and on the web, including **sleep screen** support (see below).
- While signed in, the built-in "Progress sync" is disabled *in memory only* when it points to the same KeepaPage server. If it was syncing automatically, the plugin switches on its own auto-fetch and auto-upload. Removing the plugin restores Progress sync as before.

## Installation

### Option 1: via App Store (recommended)

1. Install [App Store for KOReader](https://github.com/omer-faruq/appstore.koplugin) if you don't have it yet: copy `appstore.koplugin` into `koreader/plugins/` and restart KOReader.
2. Open **Tools (wrench icon) › App Store**, search for **tangthu**, and tap **Install**.
   - If it doesn't appear in search results, choose **Install plugin from URL** and enter `itlvd/tangthu.koplugin`.
3. Restart KOReader.

App Store will notify you whenever a new version is released.

### Option 2: manual installation

1. Download `tangthu.koplugin.zip` from the [Releases](https://github.com/itlvd/tangthu.koplugin/releases/latest) page.
2. Extract it into KOReader's `plugins` folder, keeping the `tangthu.koplugin` directory intact:

   | Device | Folder |
   |---|---|
   | Kindle | `/mnt/us/koreader/plugins/` |
   | Kobo | `/mnt/onboard/.adds/koreader/plugins/` |
   | PocketBook | `/mnt/ext1/applications/koreader/plugins/` |
   | Android | `koreader/plugins/` in internal storage |

3. Restart KOReader.

## Usage

If KOReader has saved credentials for `https://keepapage.com/opds` (or legacy `https://read.io.vn/opds`) or a custom HTTPS catalog ending in `/opds` named `KeepaPage` (or legacy `Tàng Thư` / `Tang Thu`), the plugin signs in automatically the first time you open a book.

Otherwise, tap **Tools › Sync KeepaPage** (or go to **Tools › KeepaPage › Sign in to KeepaPage…**) and enter your site URL (e.g. `https://keepapage.com`), username, and OPDS password (found in Account Settings on the web).

To sync with a single gesture without opening the menu, choose a quick gesture in **Settings › Taps and gestures › KeepaPage sync gesture** (or **Tools › KeepaPage › Quick sync gesture**). The actions *KeepaPage: sync now* (available in both the file manager and reader), *KeepaPage: upload position and highlights*, and *KeepaPage: fetch latest position and highlights* can also be freely assigned in Gesture manager.

## Reading Statistics

Open **Tools › KeepaPage › Reading statistics** (available both while reading and in the file manager). Data comes from **KOReader's built-in Reading statistics** (Tools › Reading statistics must be enabled), merged with your other devices and KeepaPage web reading time on the same account.

The statistics window has the following tabs (swipe left/right to switch, swipe down to close):

- **Overview**: last 7 days (chart, tap to toggle time ↔ pages, vs previous 7 days), daily and weekly streaks, this year, yearly goal, achievements, and all-time totals.
- **Year**: hours read, reading days, pages, books finished; 12-month bar chart (tap a bar to view books read that month); lists of books read and finished.
- **Calendar**: monthly calendar shaded by daily reading time, with the longest streak framed; current and best streaks.
- **Habits**: recent weeks heatmap, most active time of day, and most active day of the week.
- **Records**: longest reading day, most pages in a day, longest streaks, and hour milestones (1, 5, 10, 25, 50, 100… hrs).
- **Book**: current (or last read) book: progress %, reading pace (pages/hr), estimated time left, estimated finish date, time left in chapter, and last 14 days.
- **Achievements**: 45 achievements (books finished, hours read, pages, streaks, Night Owl, Early Bird…), with unlock dates and progress for locked ones. Newly unlocked achievements are announced when closing a book.
- **Yearly goal**: target number of books to finish this year, synced with the website.

A book counts as **finished** once it reaches 99% progress or when its status is set to *Finished* in KOReader.

### Sleep Screen

**Reading statistics › Sleep screen › Use reading statistics as sleep screen**. Turning it off restores your previous sleep screen.

- **Content**: overview, current book, calendar, habits, records, or random each time.
- **Background**: white background (follows night mode), or **book cover + stats card** (progress %, estimated finish date, today, 7 days, streak, yearly goal).
- **Preview** lets you preview immediately without suspending the device.

KOReader's sleep screen message and unlock gestures keep working normally. If you remove the plugin while using it as your sleep screen, select another sleep screen in Settings › Screen › Sleep screen.

### Statistics Sync

When auto-sync is enabled, statistics sync in the background at most once per hour when returning to the file manager after closing a book or when opening the statistics window. Tap **Sync statistics now** to upload and fetch at any time. The plugin uses your configured KeepaPage site URL and batches all sync payloads into a single request when supported by the server.

The actions *KeepaPage: reading statistics*, *KeepaPage: current book statistics*, and *KeepaPage: reading achievements* can also be assigned to gestures.

The sleep screen uses cached statistics to avoid scanning the database while the device sleeps. Open the statistics window to refresh totals. Use the final site URL for sign-in because authenticated requests do not follow redirects.

### Offline edits and conflicts

Install the updated server first. Fetch reads highlights without uploading edits. Sync and Upload send queued changes, including from the library. Independent note, color and style edits merge automatically. When two positions are too close to order reliably, both sides edit the same field, or an edit races a deletion, both copies stay available. Open the book and tap **Sync**. Choose **Keep this device**, **Use other device** or **Decide later**. The plugin checks the displayed version before applying your choice. Use Sync again to review another pending change. Older servers may only warn about a conflict. A missing response is never a delete in the incremental protocol.

Sign-out retains pending work locally, scoped to that site and username. Changing accounts switches highlight sync off to avoid sending local notes to the next account. Review shared files before enabling it. A clock reset or an undated legacy position requires checking the time and explicitly choosing Upload in the book.

With the updated API, unchanged books send IDs and versions. Auto-fetch coalesces reconnects for one minute. Uploads are bounded to 50 positions per sync and 192 highlight changes per page. A large backlog or rejected entry remains available for the next sync. The web editor shows up to 5,000 characters. Notes that exceed the server entry size limit remain local.
