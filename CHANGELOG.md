# Changelog

What changed in each version of DATS Coding, newest first. The form follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [1.2.2] - 2027-01-01

### Added

- While a chat works, a line above the message box says what it is doing and for how
  long, such as "Thinking" or "Writing lib/main.dart, 210 lines". When nothing comes
  for 30 seconds, it says so, and whether the other side is still there.
- A check mark on the tab of a chat that finished while another one was in front.

### Changed

- When your sign-in to Claude has ended, the chat says so and shows the command to
  sign in again.

### Fixed

- A local chat no longer waits for ever when LM Studio is gone without a word, such
  as on another PC that was turned off.

## [1.2.1] - 2026-12-31

### Added

- **Save chat**, at the right end of the chat tabs, saves the chat as a `.chat`
  file in the project folder. A click on such a file opens it in a new tab, to
  carry on there. Git leaves these files out.

### Changed

- The search of local models skips `.chat` files, unless it is for one of them.

## [1.2.0] - 2026-12-31

### Added

- A right-click in the file list offers **New subfolder…** and **Open in File
  Explorer**.

## [1.1.0] - 2026-12-30

### Added

- Local chats can keep a server or `flutter run` going while you chat, read its
  output, and send it text. Each one has a line with **Stop**.
- A project can have more than one folder, such as an app and its web API.
- Claude chats have a choice of how much Claude asks: **Ask first**,
  **Automatic**, or **Plan**.
- In Claude chats, web searches, the pages of a site, and reading in another
  folder can be allowed for the rest of the chat.
- Images in chats: paste them, drop them on the window, or use the button in the
  message box. Local models need vision for this.
- An image viewer for PNG, JPEG, GIF, WebP, BMP, and ICO files.
- A motto on the About page.

### Changed

- Builds and tests in local chats may take 30 minutes instead of 5. **Settings**
  has the limit.
- The command list has more lines: `flutter devices`, `flutter gen-l10n`,
  `flutter pub outdated`, `adb devices`, `git status`, `git diff`, and `git log`.
  Lists that you changed get them too, once.
- **Refresh files** is now in the menu above the file list.

### Fixed

- In a low window, the area around the message box scrolls instead of being cut
  off.

## [1.0.0] - 2026-12-30

First public version.

- Chats with a local model through LM Studio, or with Claude through your own
  Claude Code, in tabs.
- File changes are shown as a diff, and commands in full, before you allow them.
- A file list and a code editor with colors, folding, and search.
- Queries on PostgreSQL and Microsoft SQL Server databases.
- A memory that all chats share.
- Dark and light themes.
- One program file that needs no installation.

The app was called LM Studio Code before. At its first start, it copies the
settings, chats, memory, and database connections of that version.
