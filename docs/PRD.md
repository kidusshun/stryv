# Stryv Product Requirements Document

## 1. Product Summary

Stryv is a private macOS menu bar app for tracking how time is spent throughout the day. It records active applications, websites, window titles, idle time, focus blocks, distractions, and daily work patterns so the user can build disciplined, high-output work habits. It also blocks distracting websites for a set time and plays focus music.

Stryv started as a Windows Electron app. The native Swift/SwiftUI app in `macos/` is the active implementation.

The app is personal-first. It should feel like an honest operating dashboard for one person, not a manager tool, employee tracker, or team analytics product.

## 2. Product Goals

1. Show exactly where time goes during the day.
2. Make long work days measurable without glorifying low-quality hours.
3. Identify focus time, distraction time, context switching, idle time, and breaks.
4. Help the user improve consistency across days and weeks.
5. Keep all tracking data private and locally controlled by default.

## 3. Non-Goals

1. Team monitoring or employee productivity scoring.
2. Screenshots, webcam capture, keylogging, or invasive surveillance.
3. Billing, invoicing, payroll, or agency profitability features.
4. Cloud sync in the first implementation.
5. Mobile apps.
6. Browser extensions. Stryv reads the browser's address bar and page URL through macOS Accessibility instead.
7. Windows support. The Electron app was the Windows version; the Swift app is macOS only.

## 4. Target Platform

- Platform: macOS 14 or later.
- App: Swift and SwiftUI, with AppKit where SwiftUI has no equivalent. The menu bar popover is the main surface; a dashboard window opens from it for timelines and reports.
- Local database: macOS SQLite, stored in `~/Library/Application Support/Stryv/Tracking/activity.sqlite3`.
- Background tracking runs inside the menu bar app. Workspace and Accessibility events report app, window and browser changes. One idle deadline checks inactivity, and a temporary input monitor detects the return from idle. Report queries run on demand while the dashboard is open.
- A root launch daemon (`com.stryv.blockd`) owns the protected hosts entries and keeps blocks enforced across app quits and restarts. The menu bar app communicates over XPC and keeps personal activity data in the user's account.
- Tracking starts when macOS Accessibility is available. Stryv checks silently and opens the relevant settings pane only when requested. Tracking uses neither Screen Recording nor full browser URLs.
- Classification and day totals live in `StryvCore` as unit-tested Swift.

## 5. Priority Levels

- P0: Required for the app to function.
- P1: Important for making the app genuinely useful day to day.
- P2: Quality-of-life and deeper insight features.
- P3: Later polish or optional expansion.

## 6. Feature Roadmap

### Already Built in the Swift App

- **Website blocker.** Block a list of sites for a typed duration or preset (15 minutes to 8 hours, or the rest of the day). Once started, a block can't be stopped until it ends. A root daemon enforces it, and a native screen covers blocked pages in browsers.
- **Launch at login.** A setting in the popover (Phase 9's autostart requirement).
- **Focus music.** YouTube playlists, single videos and Shorts play in the menu bar through the youtube-nocookie embed, which works during a block. Native controls, a track list with resume, audio and video modes, and 144p video in audio mode to save data.

### Native round one

1. **Home.** A dark, on-demand dashboard with a daily activity calendar, day navigation and category totals.
2. **Settings.** Edit starter categories and prioritized rules, and add custom ones. Rules can match website domains, bundle identifiers, app names or window titles. A rule edit affects future activity. Renaming or recoloring a category also updates the way its history is displayed. Deleting a category moves its history to Uncategorized and disables its associated rules so they can be reassigned.
3. **Intent sessions.** Start and stop a timed category override from the dashboard. Apply it to all activity or to a specific match. Intent sessions take precedence over ordinary rules and leave breaks and website blocks alone. Time on the blocked-site screen isn't recorded. A silent notification appears when a session's time runs out, but not when it's stopped early.
4. **Background activity.** Stryv remains in the menu bar when the dashboard closes. It records active app and window changes, enters Break after five minutes of inactivity or on lock, and starts that Break at the last input. Video or a call that keeps the display awake in the front app counts as activity. It suspends capture when the Mac sleeps or the login session becomes inactive.

The phases below retain longer-term requirements. Round one is limited to the workflow above.

### Phase 1: App Foundation

#### P0. App Shell

Requirements:
- Stryv lives in the menu bar, with no Dock icon while only the popover is used.
- The popover opens the dashboard and shows the blocker and music controls.
- A dashboard window opens from the popover. While it is open, Stryv shows in the Dock and the app switcher.
- Tracking keeps running when the popover and window are closed.
- App stores user data locally.

Acceptance Criteria:
- Launching Stryv adds its menu bar icon and starts tracking.
- Closing the dashboard window keeps tracking active.
- The menu bar icon can reopen the dashboard.

#### P0. Local Data Store

Requirements:
- Use SQLite for local storage.
- Store activity sessions, categories, rules and tracking settings. Compute summaries from sessions when requested.
- Database should be created automatically on first launch.
- Data should remain available after app restart.

Core Tables:
- `activity_sessions`
- `tracking_preferences`

Acceptance Criteria:
- Activity data persists across restarts.
- Database migrations can be applied safely as schema changes.

### Phase 2: Automatic Activity Tracking

#### P0. Active App and Window Tracking

Requirements:
- Detect the frontmost macOS application and its focused window.
- Capture app name, bundle identifier, window title, and timestamp.
- For browsers, record the website by its domain, read from the page URL or address bar.
- React to macOS app-switch and Accessibility title/tab-change notifications instead of polling.
- Do not store duplicate data unnecessarily when nothing changes.

Acceptance Criteria:
- Switching from one app to another creates distinct tracked activity.
- Remaining in the same app continues the same activity session.
- App usage can be reconstructed into a timeline.

#### P0. Session Merging

Requirements:
- Combine consecutive events with the same activity and category into one session.
- A session starts when the active app/window changes.
- A session ends when another app/window becomes active, the machine goes idle, or tracking stops.
- Very short interruptions should be mergeable using a configurable grace period.

Acceptance Criteria:
- The dashboard shows clean sessions rather than noisy 5-second samples.
- App totals are calculated from session durations.

#### P0. Idle Detection

Requirements:
- Detect when the user is away from the computer.
- Default idle threshold: 5 minutes. Idle time starts at the last input, so the wait isn't counted as app usage.
- While the front app keeps the display awake, such as during video or a call, the user counts as present.
- Locking the screen starts idle time. Sleeping the Mac suspends tracking until wake.
- Mark idle time separately from active app usage.
- Resume normal tracking when the user becomes active again.

Acceptance Criteria:
- Leaving the computer does not inflate app usage totals.
- Idle time is left out of the daily timeline and shows as a gap.

### Phase 3: Daily Dashboard

#### P0. Today View

Requirements:
- Show total tracked time for the current day.
- Show active time, idle time, and break time.
- Show top apps by duration.
- Show a chronological timeline of the day. Neighboring activity with the same main category stays in one block of any length until a gap of more than five minutes. Long stretches in different categories stay separate.
- Show current active app/session.

Acceptance Criteria:
- User can open Stryv and immediately see where today's time has gone.
- Totals update while the app is running.

#### P1. App and Website Detail

Requirements:
- Selecting an app or website in the daily report shows its sessions for that day.
- Show total duration, first used, last used, and available window titles.
- Group websites by domain across browsers. Browser app totals include their website sessions, while the calendar counts each session once.
- Allow app category assignment through classification rules.

Acceptance Criteria:
- User can understand not only which app consumed time, but when and why.

### Phase 4: Categories, Rules, and Intent Sessions

#### P1. Activity Categories

Requirements:
- Start with Work, Creative, Learning, Communication, Personal, Entertainment, Break and Uncategorized.
- Allow category colors.
- Allow custom categories.
- Categories should include behavior flags:
  - `is_focus`
  - `is_work`
  - `is_break`
  - `is_idle`
  - `is_distracting`
  - `idle_detection_exempt`
  - `distraction_blocker_enabled`
- Category flags are planned for later report calculations.

Acceptance Criteria:
- App totals can be grouped by category.
- Categories can be changed without losing historical sessions.
- Work time, focus time, break time, idle time, and distraction time can be calculated from category flags.

#### P1. Automatic Classification Rules

Requirements:
- User can define rules based on app name, bundle identifier, website domain, or window title keywords.
- Rules assign categories automatically.
- Rules inherit behavior from the assigned category.
- Rules can be enabled, disabled, edited, and deleted.
- Rule matching should support priority order when multiple rules match.

Acceptance Criteria:
- Repeated apps/sites are categorized automatically after a rule is created.
- Rule changes can be applied to future activity and optionally historical activity.

#### P1. Intent Sessions

Requirements:
- User can start a temporary intent session for a specified duration.
- Intent sessions assign a productive category to specific apps/sites that are normally distracting.
- User can define intent session name, duration, category, and allowed app/site match rules.
- Example: TikTok, Instagram, and YouTube are normally Social or Distraction, but can be treated as Creative or Learning during a 45-minute "Content Research" intent session.
- Intent sessions end automatically when their duration expires.
- User can manually stop an active intent session.
- Intent session categorization should not permanently change default app/site rules.
- Categorization priority should be:
  1. Privacy exclusions or pause tracking
  2. Active intent session match
  3. User classification rules
  4. Default app/site category
  5. Uncategorized

Acceptance Criteria:
- User can temporarily use normally distracting apps/sites for intentional productive work.
- Reports can distinguish intentional productive use from ordinary distracting use.
- When the intent session ends, apps/sites return to their normal categorization.
- Dashboard shows the active intent session and remaining time when one is running.

### Phase 5: Focus and Distraction Analysis

#### P1. Focus Time Detection

Requirements:
- Count uninterrupted sessions in focus-eligible categories as focus time.
- Default minimum focus block: 25 minutes.
- Context switches below a grace period should not always break focus.
- Show total focus time for the day.

Acceptance Criteria:
- User can see how much of the day was meaningful focused work.
- Focus time is separate from raw active computer time.

#### P1. Distraction Tracking

Requirements:
- Track time spent in categories marked as distracting.
- Show number of distraction sessions.
- Show when distractions occurred.
- Show top distracting apps/sites.

Acceptance Criteria:
- User can identify the biggest sources and times of distraction.

#### P1. Context Switching

Requirements:
- Count app/category switches during active work.
- Show context switches per hour.
- Highlight fragmented periods of work.

Acceptance Criteria:
- User can distinguish steady work from scattered work.

### Phase 6: Reports and Trends

#### P1. Daily Report

Requirements:
- Generate a daily summary containing:
  - Total active time
  - Focus time
  - Idle time
  - Break time
  - Distraction time
  - Top apps
  - Top categories
  - First active time
  - Last active time
  - Longest focus block
  - Context switch count

Acceptance Criteria:
- User can review a completed day in under one minute.

#### P2. Weekly Report

The first version adds a Week view to the calendar with daily screen-time bars, the week's
total and daily average, and rankings by category or by app and website. It uses the Mac's
calendar week. The current week's average includes the days through today. Breaks are
left out of the daily timeline and screen time.

Requirements:
- Show trends across the last 7 days.
- Include daily active time, focus time, distraction time, and start/end times.
- Show best day, weakest day, and average focus per day.

Acceptance Criteria:
- User can see whether discipline is improving over time.

#### P2. Historical Search and Filtering

Requirements:
- Filter by date range, app, category, and title keyword.
- Search past sessions.
- Compare two days.

Acceptance Criteria:
- User can answer questions like "How much time did I spend in VS Code last week?"

### Phase 7: Goals and Workday Structure

#### P2. Daily Goals

Requirements:
- Allow daily targets for:
  - Active time
  - Focus time
  - Maximum distraction time
  - Latest acceptable start time
  - Minimum number of deep work blocks
- Show progress toward goals on the dashboard.

Acceptance Criteria:
- User can measure the day against personally defined discipline targets.

#### P2. Break Awareness

Requirements:
- Detect long continuous work periods.
- Notify user after configurable work duration.
- Track breaks separately from idle time when possible.
- Warn when the day contains too few breaks.

Acceptance Criteria:
- Stryv helps sustain long work days without confusing exhaustion for productivity.

#### P2. Workday Boundaries

Requirements:
- Detect first activity and last activity each day.
- Show work span separately from active work time.
- Support user-defined planned work windows.

Acceptance Criteria:
- User can see both "time at computer" and "real active work."

### Phase 8: Privacy and Control

#### P1. Privacy Exclusions

Requirements:
- Allow excluding specific apps from title tracking.
- Allow excluding apps entirely from tracking.
- Allow masking window titles for selected apps.
- Provide a pause tracking button.

Acceptance Criteria:
- Sensitive activity can be hidden or ignored without disabling the whole app.

#### P2. Data Management

Requirements:
- Export data as CSV or JSON.
- Delete all data.
- Delete a specific day.
- Rebuild summaries from raw sessions.

Acceptance Criteria:
- User owns the data and can inspect, export, or remove it.

### Phase 9: Desktop Integration

#### P1. Autostart on Login

Requirements:
- Option to start Stryv at login (through `SMAppService`).

Acceptance Criteria:
- Tracking can begin automatically each day.

#### P2. Notifications

Requirements:
- Notify when the user enters a distraction category for too long.
- Notify when focus goal is reached.
- Notify when break reminder triggers.
- Notifications can be disabled individually.

Acceptance Criteria:
- Notifications are useful, configurable, and not noisy.

#### P3. Global Shortcuts

Requirements:
- Shortcut to pause/resume tracking.
- Shortcut to open dashboard.
- Shortcut to start a focus block.

Acceptance Criteria:
- Common actions are accessible without opening the full app manually.

### Phase 10: Advanced Personal Features

#### P2. Manual Corrections

Requirements:
- Edit session category.
- Split a session.
- Merge adjacent sessions.
- Delete a session.
- Add a manual note to a session.

Acceptance Criteria:
- User can fix tracking mistakes without editing the database directly.

#### P2. Notes and Intent

Requirements:
- Allow optional daily note.
- Allow optional session note.
- Allow marking a session as intentional or accidental.

Acceptance Criteria:
- Reports can distinguish deliberate work from drift.

#### P3. Calendar Integration

Requirements:
- Optional calendar import.
- Show meetings on timeline.
- Compare planned events against actual tracked activity.

Acceptance Criteria:
- User can see whether planned work matched reality.

#### P3. Website-Level Tracking

Requirements:
- Track websites by domain from the browser's URL, not by guessing from window titles.
- Support the browsers the blocker supports: Safari, Chrome, Arc, Brave, Edge, Firefox, Zen, Opera, Vivaldi and others.

Acceptance Criteria:
- Web usage can be categorized accurately enough for personal productivity analysis.

## 7. Implementation Order for the Swift App

1. Round one dashboard, tracker, local storage, categories, rules and intent sessions.
2. App and website detail, then tracking exclusions.
3. Category behavior for focused work, distraction and idle exemptions.
4. Connect tracking to the blocker (for example, count a block as focus time).
5. Focus time, distraction time, and context switch metrics.
6. Daily report.
7. Weekly report and historical filtering.
8. Daily goals and break awareness.
9. Manual corrections.
10. Export/delete data controls.
11. Notifications and global shortcuts.
12. Calendar integration.

## 8. Technical Stack

- Swift and SwiftUI, with AppKit for the menu bar, popover and overlay windows.
- XcodeGen project (`macos/project.yml`), built with `macos/Scripts/build.sh`.
- `StryvCore` static library for shared, testable logic; Swift Testing for unit tests.
- macOS SQLite for local data, with no added runtime database dependency.
- `NSWorkspace` and Accessibility (`AXObserver`) for activity tracking.
- `SMAppService` for launch at login.

## 9. Key Product Principles

1. Local-first: data should stay on the machine unless the user explicitly adds sync later.
2. Transparent: the user should always know what is being tracked.
3. Correct before pretty: inaccurate time tracking ruins trust.
4. Focus over vanity: raw 18-hour spans matter less than real focused output.
5. Low friction: the app should run quietly without constant manual input.
