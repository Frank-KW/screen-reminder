# Screen Reminder

A Mac app that shows what you should be doing right now.

- Add tasks with a start time, an end time, repeat days and an optional photo.
- Choose **Display** (⇧⌘D) to see what’s due in the current window, or **Full Screen** (⇧⌘R) to fill the screen. Press **Esc** or choose **Back to Schedule** to return.
- Add up to 8 **world clocks** (⇧⌘K). They sit along the bottom of the display, like the Mac and iPhone world clock widget.
- Choose **Local time** or one of your world clocks when creating or editing a reminder or event. The schedule shows its clock. Renaming or removing a world clock leaves saved schedules set to their original clock.
- Add one-off **events** (⇧⌘E): pick a day on a calendar, a start and end time, and up to 5 notifications (at the time, or minutes, hours, days or weeks before). macOS pops them up even when the app is closed. If you turn notifications off, the app shows them itself while it is open.
- **Back up** everything to one file (File → Export Backup…, ⇧⌘B) and **restore** it later (File → Restore from Backup…, ⌥⇧⌘B). You can restore events only, or everything. Before a restore, the app saves your current data in `~/Library/Application Support/Reminder/Backups`.
- The display shows live CPU, memory, GPU, power and thermal readings. It samples every three seconds while open. Unsupported readings appear as a dash. The monitor adapts code from [AirStats](https://github.com/byrencheema/airstats/tree/ae5b123899aafbc93ad9c7bdc05cc5656a65fc27).
- The display drifts slowly so nothing burns into the screen.

Needs macOS 13 Ventura or later.

## Install

1. Open the [Releases](../../releases) page and download the newest `Screen-Reminder-x.y.z.zip`.
2. Double-click the zip. Drag **Screen Reminder** into **Applications**.
3. Open it.

**Versions 1.0.0 through 1.0.4 and 1.0.9 use ad-hoc signing.** If macOS says it "could not verify" the app, follow these steps on first launch:

1. Click **Done** on the warning.
2. Open **System Settings → Privacy & Security** and scroll down.
3. Next to "Screen Reminder was blocked", click **Open Anyway**, then confirm.

## Build from source

```bash
swift test
```

```bash
open ReminderApp.xcodeproj
```

Then press Run in Xcode.

## Releasing

You need, once per Mac:

1. A **Developer ID Application** certificate in your keychain. Only the team's Account Holder can create one: Xcode → Settings → Apple Accounts → (account) → (team) → Manage Certificates → + → Developer ID Application, or developer.apple.com → Certificates → +. Export it with its private key as a .p12 and open that on the release Mac.
2. A saved notary login. Make an app-specific password at account.apple.com, then run this and paste it when asked:

   ```bash
   xcrun notarytool store-credentials screen-reminder-notary --apple-id YOUR_APPLE_ID --team-id YOUR_TEAM_ID
   ```

Then for each release:

```bash
scripts/release.sh 1.0.0
```

```bash
gh release create v1.0.0 "dist/Screen-Reminder-1.0.0.zip" --title "Screen Reminder 1.0.0" --notes "First release."
```

Without a Developer ID certificate, `scripts/release.sh 1.0.0 --unsigned` makes the same zip without Apple's check. People then need the "Open Anyway" step above.
