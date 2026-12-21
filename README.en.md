<div align="center">

<img src="assets/icons/paper-check-v1/papertodo-256.png" width="96" height="96" alt="PaperTodo icon">

# PaperTodo · A Sheet of Paper

**A few quiet, useful, unobtrusive pieces of paper on your desktop.**

A lightweight paper-centered Windows app built with native WPF, with optional outline view, synchronization and an Android companion. No account is required.

![version](https://img.shields.io/badge/version-v0.0.3-3b82f6) ![platform](https://img.shields.io/badge/platform-Windows%20x64-555) ![.NET](https://img.shields.io/badge/.NET-10-512bd4) ![UI](https://img.shields.io/badge/UI-WPF-0078d4)

**Language: [中文](README.md) | English**

[GitHub source](https://github.com/A-LIGE-Z/papertodo) · [Releases](https://github.com/A-LIGE-Z/papertodo/releases)

</div>

---

## Preview

| Papers |
| :---: |
| <img src="screenshots/Home.jpg" alt="Desktop papers" width="100%"> |

| Markdown Preview |
| :---: |
| <img src="screenshots/Md.jpg" alt="Markdown preview" width="100%"> |

| Capsule Mode | Advanced Capsules |
| :---: | :---: |
| ![Capsule mode](screenshots/Pill_Mode.gif) | ![Auto-docked capsules](screenshots/Pill_Plus.gif) |
| Papers can collapse into small capsules to save desktop space. | Collapsed capsules dock to screen edges and slide out on hover. |

---

## Philosophy

- **Paper first** - Each paper is an independent borderless desktop window; an optional outline view is also available.
- **Ready immediately** - Write when you need to, check things off when done. Position, size, pin state, and content are saved automatically.
- **Keep it lightweight** - No account, tagging or archive system. Outline view, synchronization and due reminders are optional.
- **Native implementation** - Built with WPF. No WebView, Tauri, or Electron, and no MSIX / Store / AppX constraints.
- **Interaction first** - Lightweight does not only mean low resource usage. It also means short workflows, low cognitive load, and little visual noise.

> No unnecessary interaction layers. No unnecessary visual focus.

---

## Features

- **Multiple independent papers** - Each paper is its own window.
- **One app, two paper types**:
  - **Todo paper**: one item per line. Check, edit, delete, and clear completed items.
  - **Note paper**: plain text with lightweight Markdown-style highlighting and three Markdown rendering modes.
- **Capsule mode** enabled by default - Click the top-right control to collapse a paper into a pinned mini capsule, saving desktop space and bringing it back when needed.
- **Auto-docked capsules** enabled by default - Collapsed capsules dock to screen edges; multi-monitor layouts are supported, and individual capsules can be dragged to another side or monitor.
- **Minimal interaction layers** - Fast, direct, lightweight controls.
- **Script capsules** - Start a note with `!p` / `!power` to quickly run scripts from the note and make full use of the capsule system.
- **Link notes to todos** - Drag a note onto a todo item to link it, then open the linked note directly from that item.
- **Theme switching** - Follow system, light, and dark modes.
- **Five color schemes** - SiYuan by default, plus Warm Paper, Ink, Forest, Rosy and custom colors.
- **Multi-language UI** - Chinese, English, Japanese, and Korean, selected from the system UI language.
- **Startup at login** - Run PaperTodo when Windows starts.
- **Custom tray icon** - If `PaperTodo.ico` exists next to the executable, it is used instead of the embedded icon.
- **Data safety** - Auto-saves to `data.json` next to the app and keeps `data.backup.json`; temporary writes reduce corruption risk on abnormal exit.
- **Native paper experience** - Built with native WPF controls for a smooth and efficient desktop feel.
- **Command-line friendly** - Show, hide, toggle, and create papers from startup arguments, making it easy to call PaperTodo from hotkey tools or scripts.

---

## Paper Features And Manual

## Paper Window

**Basic actions**

- **Move and resize**
- **Pin on top**: the type icon in the top-left corner is also the pin toggle.
- **Create**: create todo and note papers from the top-right buttons.
- **Open with external editor**: click the `MD` button to open the current note in an external editor. The suffix can be customized in settings.
- **Set title**: paper titles can be customized.

**Capsules And Edge Docking**

- **Collapsed capsules**: Papers can collapse into pinned mini capsules to save desktop space and reopen quickly.
- **Auto docking**: Collapsed capsules can dock to screen edges and slide out on hover.
- **Multi-screen queues**: Drag an individual edge capsule to the left side, right side, or another monitor; it joins the matching edge queue when released.
- **Collapse all**: The master capsule can collapse or expand all edge capsules, and dragging it adjusts that queue's starting height.

---

### Todo

Good for today's tasks, temporary items, and small desktop checklists.

**Basic actions**

- **Check as done**
- **Add item**
- **Drag to reorder** - Hold the `≡` handle on the right and drag up or down.
- **Drag to delete** - Drag an item to the bottom delete area.
- **Paste multiple lines** - Lines are split into separate todo items, with common list prefixes cleaned up.
- **Visual size** - Choose Small / Medium / Large / Extra Large todo item sizes in settings.
- **Undo / redo** - `Ctrl+Z` / `Ctrl+Y`

**Linked notes**: Drag a note from its title bar onto a todo item to create a link. The todo item then shows an entry point to open the linked note. When "show linked note names" is enabled, the note title is shown next to the item.

---

### Note Paper

Note paper is not a full Markdown editor. It only helps a sheet of paper stay a little clearer.

**Formatting shortcuts**

- `Ctrl+B` - Bold.
- `Ctrl+I` - Italic.
- `Ctrl+K` - Insert link.
- `Ctrl+Z` / `Ctrl+Y` - Undo / redo.
- `Ctrl + mouse wheel` - Zoom note text in 10% steps. Click the percentage indicator in the bottom-right corner to reset to 100%.

**Supported Markdown**: headings `#` to `######`, bold `**text**`, italic `*text*`, strikethrough `~~text~~`, unordered lists `-`, ordered lists `1.`, block quotes `>`, horizontal rules `---` / `***` / `___`, inline code `` `code` ``, fenced code blocks, links `[label](URL)`, and a small set of single-line inline HTML tags (`b/strong/i/em/s/del/u/code/a href`).

**Not supported**: images, tables, attachments, embedded content, block-level HTML, or complex block editing.

**External editing**: The `MD` button in the title bar opens the current note as a temporary `.md` file with the system default editor.

**Custom suffixes**: The `MD` button can use system-associated suffixes such as `.txt`, `.html`, or `.bat`; Windows handles the temporary file with the associated app.

**Script capsules**: Put `!p` / `!power` on the first line of a note, and the remaining content runs as a PowerShell script. When collapsed, the note shows a lightning capsule; left-click runs it, and right-click opens the paper for editing. Use `!pf` / `!powerf` to send the script to a persistent PowerShell process.

> Only run local scripts you trust. Do not run script content from unknown sources.

---

## Settings

- **Appearance** - Theme, color scheme, todo visual size, capsule title display length, normal tooltips, and animations.
- **Fullscreen topmost mode** - When an external fullscreen window is detected, choose whether papers and edge capsules temporarily step back or stay above fullscreen content.
- **Todo and notes** - Linked notes for todos, linked note names, and whether linked notes appear as capsules.
- **Title bar buttons** - Hide the new todo, new note, or external open button separately.
- **External open** - Customize the temporary file suffix used when opening the current note with the system default editor.
- **Script capsules** - Prefer PowerShell 7, hide script run windows, and enable a persistent PowerShell process.
- **Capsules** - Capsule mode, auto docking, multi-screen left/right queues, keeping the edge capsule when expanded, and the collapse-all master capsule.

## Tray Entry

PaperTodo has no main window. The tray icon is the only global entry point.

### Tray Actions

- **Left-click or right-click the tray icon** - Open the menu to show all papers or sync now when sync is enabled. Windows PCs share paper size, relative position and visibility.
- **Settings** - Open the settings window for theme, color scheme, Markdown parsing, startup, title bar buttons, linked notes, and capsule options.
- **Delete paper** - Click the `×` on the right side of a paper row, then choose Confirm or Cancel.

### Startup Arguments

These can be used from external hotkey tools, scripts, or Windows shortcuts:

```text
PaperTodo.exe --show       Show and bring back all papers
PaperTodo.exe --hide       Hide all papers while keeping the app running in the tray
PaperTodo.exe --toggle     Hide all if any paper is visible; otherwise show all
PaperTodo.exe --new-todo   Create a new todo paper
PaperTodo.exe --new-note   Create a new note paper
PaperTodo.exe --exit       Save state and exit
```

The `--` prefix is optional, and a few aliases are supported, such as `open` for `show` and `quit` for `exit`.

If PaperTodo is already running, starting it again with arguments will not create a second process. The command is forwarded to the existing instance. Starting it again without arguments shows and brings back all papers.

---

## Data And Files

Data is stored in the application directory:

```text
PaperTodo/
├─ PaperTodo.exe
├─ data.json          Main data file
├─ data.backup.json   Backup written before saving; used when the main file is damaged
└─ PaperTodo.ico      Optional custom tray icon, used before the embedded icon
```

> Warning: Do not place the app in a read-only directory, or it may be unable to save data.

---

## Download And Verification

Each Release provides just two downloads:

- **Windows `...-self-contained-small.exe`** - A portable executable including the .NET Desktop Runtime. Download and run it without installation or a separate runtime.
- **Android `PaperTodo-android-v<version>.apk`** - A production-signed APK to download and install.

Publishing waits for both clients' quality checks and builds; stable releases require explicit acceptance confirmation. Signatures, checksums and source identity remain in GitHub Actions build evidence instead of additional Release attachments.

Release notes are automatically extracted from the matching version section in [`CHANGELOG.md`](CHANGELOG.md).

---

## Build And Dependencies

```powershell
dotnet build -c Release
```

Run `./scripts/build.ps1` to create the self-contained compressed package and checksums in `dist/PaperTodo-v<version>/`. Use `-Run` to save and exit the current instance, back up its launcher and data, update the launcher and start the new build. Cloud releases include this Windows portable executable and the production-signed Android APK.

Windows and Android share product version **0.0.3**, maintained in `PaperTodo.csproj` and `mobile/pubspec.yaml`. Android's `+7` is a separate, increasing installation build number.

The root contains Windows sources and the local launcher. `mobile/`, `server/`, `tests/` and `scripts/` contain Android, the optional sync server, regression tests and build/launch scripts. Distributable packages live in `dist/`; `输出/`, `obj/`, `bin/` and `mobile/build/` can be regenerated. Keep user backups in `backups/` and `archive/backups/`; update backups live in `backups/updates/`.

Historical documents: [delivery review](docs/reviews/DELIVERY_REVIEW_2026-10-31.md), [sync and Android plan](docs/plans/PROMPT_SYNC_AND_MOBILE.md), and [Markdown example](docs/examples/md-sample.md). Historical version references are preserved.

## Sync and Android

Configure the same WebDAV, S3-compatible storage or standalone server on both devices. Credentials and device settings remain local; only paper content, items and deletion records are uploaded. Conflicts on the same item use the newest timestamp and a deterministic tie rule. Local backups are retained before applying remote changes; failed or rejected writes are not reported as successful.

Older builds uploaded complete settings. Upgrading both clients sanitizes the current remote document, but does not remove historical remote backups; rotate previously exposed credentials if you used those builds. Android background jobs and reminders are subject to system power restrictions and are not exact-time guarantees. See [Android instructions](mobile/README.md) and [standalone server deployment](server/README.md).

- **Windows / .NET 10 / WPF** - Runtime and UI framework.
- **[AvalonEdit](https://github.com/icsharpcode/AvalonEdit)** - Note editing and lightweight Markdown highlighting.
- **[Hardcodet.NotifyIcon.Wpf](https://github.com/hardcodet/wpf-notifyicon)** - Tray icon and menu.

## Thanks

Thanks to the [linux.do](https://linux.do/) community.

---

## Star History

[![PaperTodo Star History Chart](https://api.star-history.com/svg?repos=snownico0722/PaperTodo&type=Date)](https://star-history.com/#snownico0722/PaperTodo&Date)
