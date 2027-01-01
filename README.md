<img src="assets/logo.png" alt="" width="96">

# DATS Coding

A Windows app for working on a code folder with an AI model: a local one through
LM Studio, or Claude through your own Claude Code. It has chats, a file list,
and a code editor in one window, and chats can query your databases. With a local
model it needs no internet.

The [changelog](CHANGELOG.md) says what is new in each version.

## Start

You need 64-bit Windows and [LM Studio](https://lmstudio.ai) 0.4 or newer, on
this PC or [another one](#lm-studio-on-another-pc).

1. In LM Studio, download a model and turn on the local server (Developer page).
2. Start the app, choose **Open folder**, and pick the folder with your code.
3. Pick a model at the top right. If it is not loaded, the app offers **Load**
   and asks for a context length. 32768 tokens or more works best; the app warns
   below 16384.
4. Type what you want. **Enter** sends, **Shift+Enter** starts a new line.

Keep your projects in git, so that you can always go back.

## Chats

**New chat** opens a tab with a **Local model** or **Claude**. Several chats can
work at the same time in the same folder. Dots on a tab mean that the chat is
working, a hand that it waits for your answer, and a check mark that it finished
while you were elsewhere. The tabs come back when you open the folder again. Closing
a tab removes the chat from the app.

While a chat works, the line above the message box says what it is doing and for how
long. When nothing has come for 30 seconds, it says that too, and whether LM Studio,
Claude Code, or the command is still there.

**Images:** paste them, drop them on the window, or use the button in the message
box. That works in Claude chats, and in local ones if LM Studio says that the
model has vision. Large ones are made smaller first. A message can have 10.

**Save chat**, at the right end of the tabs, puts the chat in the project folder as
a `.chat` file, with its images. After the first time, it updates that file. Click a
`.chat` file in the list to open it in a new tab and carry on:

- A local model gets the earlier messages again, as far as they fit.
- Claude goes on with a copy of its conversation, if Claude Code still has it on this
  PC for this folder. Otherwise it gets the earlier messages as text.
- What you allowed does not come back: the chat asks first again.

The file holds everything in the chat, also file contents and query results. The app
adds `*.chat` to the project's `.gitignore`, so that git leaves these files out.

### Local model

- It can list, read, and search the project, change files, and run commands. Its
  file tools cannot leave the project's folders or change `.git`.
- **Undo** on a change puts the file back, if nothing has changed it since. It is
  gone after the app restarts.
- Commands run in Windows PowerShell and are stopped after 5 minutes, builds and
  tests after 30. The time for builds is in **Settings**.
- A server or `flutter run` can keep running while you chat. Each one has a line
  with **Stop** above the message box. The model can read its output and send it
  text, such as `r` for a hot reload. A chat can have 4. They end when you close
  the chat or the app.
- It pauses after 40 steps and offers **Continue**. In a long chat, the oldest
  parts are shortened or left out to fit the context.
- It gets the first 6000 characters of `AGENTS.md` in the open folder, or of
  `CLAUDE.md` if there is no `AGENTS.md`, as instructions.

### Claude

Claude chats run your own Claude Code, with your sign-in and your plan's limits.
The app has no sign-in of its own and does not read your credentials. Each PC
needs an internet connection and Claude Code:

1. Install it from <https://code.claude.com/docs/en/setup>. The copy in
   Anthropic's extension for VS Code or Antigravity also works.
2. Sign in with `claude auth login`, or in that extension.

Good to know:

- Your messages and the files Claude reads go to Anthropic.
- The choice below the message box says how much Claude asks in this chat:
  - **Ask first:** before changes and commands. New chats start with this. Claude
    Code still runs harmless commands that only read, and anything your own Claude
    Code settings allow, without asking.
  - **Automatic:** Claude Code decides what is safe and does it.
  - **Plan:** Claude only looks, then shows a plan. After **Start work** it asks
    first again.
- The app's own rules for databases, the memory, and Claude's settings in the
  project hold in all three.
- Questions about web searches, pages, and reading in another folder can be
  allowed for the rest of the chat.
- There is no **Undo** for Claude's file changes.
- The app does not use a Claude Code that is set up with an API key or another
  provider.
- If a project has Claude Code settings that can start programs, the app asks
  whether you trust it.

## A second folder

If your app and its web API are in two folders, open one, then choose **Add folder
to project…** in the menu above the file list. Chats can then work in both. The app
remembers it for this project. The cross beside an added folder takes it off the
list; nothing is deleted.

## What asks first

A file change is shown as a diff, and a command in full, before you allow it.
Read commands first: once allowed, they run with your own Windows rights and can
reach outside the open folder.

Two switches under the message box turn questions off, for all chats. Both are
off at first.

- **Apply edits without asking** covers file changes in the project. Claude's
  changes in `.git`, `.claude`, and `.mcp.json` still ask.
- **Run build commands without asking** covers the command list in **Settings**.

> **Careful with both on.** Builds and tests run code from the project, so a
> model can then write code and run it without you seeing it first.

### The command list

It starts with the usual `flutter`, `dart`, `dotnet`, and `msbuild` commands, and
with `git status`, `git diff`, `git log`, and `adb devices`. Commands that send
something out, change a phone or a database, or add packages are not on it.
There are two kinds of lines:

- `flutter test` also allows options after it. It still asks if the command is
  combined with another one or reaches outside the project.
- `= git add .; git status` allows exactly that text and nothing else. It is not
  checked further, so it may combine commands or reach outside the folder.

When a command is not on the list, **Run, and add to command list** adds it. The
line it will add is shown below the buttons.

## Memory

Say "save to memory path to adb", and the model finds the value and saves it.
Every chat on this PC gets the memory, in all projects. "Forget" and "change in
memory" work too.

- **Memory** at the top shows the text, to read or edit.
- It is one file, `%APPDATA%\DATS Coding\memory.md`. The version before the last
  change is in `memory.bak`.
- A change is saved without a question only if your latest message has a word
  such as "memory", "remember", or "forget". Otherwise the app asks, whatever the
  switches say. **Undo** works here for Claude too.
- Models get at most the first 6000 characters. A local model with a short
  context gets less.
- Do not store passwords in it. Claude chats send it to Anthropic.

## Databases

Chats can look at the tables of PostgreSQL and Microsoft SQL Server databases and
run queries. **Databases** at the top lists your connections. They are for all
projects on this PC.

1. Choose **Add** and fill in the server, database, user, and password. The usual
   port is filled in. For SQL Server, `server\instance` works too.
2. Choose **Test**. If something is wrong, it says what, and where to change it.
3. Choose which chats may use it. At first that is only local ones, because
   Claude chats send what they read to Anthropic.
4. Choose the connection in **Database** below the message box.
5. Ask, for example, "which customers ordered nothing this year?"

**Database** below the message box says which connection the chats work with. It
is one choice for all open chats, from the next message or query on, and the app
remembers it for each project. Chats cannot use the other connections. **None**
switches databases off, and **All** lets the model pick. The choice does not
change which chats may use a connection: if the one you chose is not for this
kind of chat, that is shown beside it. A question that is already waiting keeps
the connection that it shows.

**Use a database user that may only read,** unless chats should make changes. That
is the only protection that does not depend on this app.

- One query that certainly only reads runs at once, in a way that cannot keep a
  change. Its card shows the SQL.
- Everything else shows the connection, server, database, and complete SQL, and
  waits for **Run** or **Decline**. This also happens to some harmless queries,
  such as ones that call your own functions. The two switches do not change it.
- The app checks only SQL that goes through its database tools. A command such as
  `psql` or `sqlcmd` that a model runs is a command like any other.
- Changes in one step are saved together or not at all, except for a few that
  servers do not allow this for, such as creating a database. If the connection
  breaks during a change, the app says that the outcome is unknown and does not
  try again.
- A result has at most 200 rows and 24,000 characters. A query is stopped after 30
  seconds, or with **Stop**.
- Results are saved with the chat, unencrypted.

**Encrypt the connection** is on at first, and the app never goes on without it by
itself. Many servers make their own certificate, which this PC does not trust.
Then **Test** says so, and you can turn on **Trust server certificate**. The
connection is still encrypted, but the app no longer checks that it is the right
server.

Passwords are encrypted for your Windows account on this PC. Models never get
them. On another PC, enter the connections again.

## Files and editor

Each file you click opens in its own tab, and a dot marks unsaved changes. When a
model changes an open file, its tab shows the new text. A tab with unsaved
changes keeps yours, and the app warns you before saving over the newer file.

| Keys | |
| --- | --- |
| Ctrl+S | Save |
| Ctrl+W, or middle-click on the tab | Close the file |
| Ctrl+Tab, Ctrl+Shift+Tab | Next or previous file |
| Ctrl+Z, Ctrl+Y | Undo, redo |
| Ctrl+F, Esc | Search in the file, close the search |
| Tab, Shift+Tab | Indent the way the file does, or take it back |
| Ctrl+/ | Turn lines into comments and back |

- **Colors:** Dart, C#, C and C++, Java, Kotlin, Go, Rust, Python, JavaScript,
  TypeScript, HTML, XML (also XAML and project files), CSS, JSON, YAML, SQL,
  PowerShell, shell, and Markdown. Other files open as plain text.
- **Ctrl+/** does nothing in files without line comments, such as XML and JSON.
- **Folding:** the arrows beside the line numbers. Folded code is still saved.
- **Long files:** above 1000 lines, 40,000 characters, or 2000 characters in one
  line, a file opens in a plain editor, so that typing stays fast. It has no
  colors, line numbers, folding, search, Ctrl+/, or Shift+Tab.
- Only UTF-8 text files up to 2 MB can be opened.
- **Images:** PNG, JPEG, GIF, WebP, BMP, and ICO files up to 40 MB are shown.
  Ctrl+wheel zooms, and dragging moves.

Right-click in the list for **New subfolder…** and **Open in File Explorer**, and
on a `.chat` file also for **Open as text**.

Drag the lines between the file list, chat, and editor to resize them.
Double-click a line to reset it.

## Settings

The gear at the top right.

- **LM Studio address:** `http://127.0.0.1:1234` at first.
- **API token:** only if you turned on authentication in LM Studio. It is saved
  unencrypted.
- **Thinking effort** and **Temperature:** the model's own defaults unless set.
  For local models only.
- **Claude Code program:** only if Claude chats cannot find it.
- **Build commands that may run without asking:** the [command
  list](#the-command-list).
- **Time limit for builds:** 30 minutes at first. For local chats only.
- **Dark theme:** on at first. Off gives a light theme with a blue tint.

### LM Studio on another PC

1. On that PC, turn on **Serve on Local Network** in LM Studio's server settings.
2. Find that PC's own network address: run `ipconfig` there and take the IPv4
   address of its Wi-Fi or Ethernet. LM Studio may show the address of a virtual
   network instead, often `172.…`, which other PCs cannot reach.
3. Enter it in **Settings** here, for example `http://192.0.2.20:1234`.

If it does not connect, a firewall on that PC may be blocking it.

## Copy to another PC

It needs 64-bit Windows 10 or 11. PCs with an ARM processor need Windows 11. For
the app itself nothing has to be installed. Copy one of these:

- **Single file:** `dist\DATSCoding.exe`. Put it in a folder of its own where
  you can save files, not in Program Files. It unpacks the app (about 33 MB) into
  `DATSCoding-files` beside it, and checks and repairs those files at each
  start. Do not keep files of your own in there.
- **Folder:** all of `build\windows\x64\runner\Release`, not only the `.exe`.
  Start `dats_coding.exe` in it.

The app is not signed, so Windows may warn about it on another PC.

**To update,** close the app and replace the file or folder. **To remove it,**
close it and delete the file and `DATSCoding-files`, or the folder. Your data
stays until you delete it too.

### Where your data is

Each PC has its own. To take the memory along, copy `memory.md`.

| What | Where |
| --- | --- |
| Memory | `%APPDATA%\DATS Coding\memory.md` |
| Chats, their images, and open tabs | `%APPDATA%\DATS Coding\chats` |
| Database connections | `%APPDATA%\DATS Coding\databases.json` |
| Settings | `%APPDATA%\DATS Coding\settings.json` |

Claude Code also keeps its own copy of Claude chats, which closing a tab does not
delete.

### If you used it as LM Studio Code

That was the name of this app before. At its first start, DATS Coding copies your
settings, chats, memory, and database connections with their passwords. Close the
old app first; otherwise DATS Coding asks you to.

It only copies, so the old data stays as a backup, and what you do in one app does
not show up in the other. When everything is there, you can delete these:

- the old `LmStudioCode.exe` and the folder `LmStudioCode-files` beside it, or the
  old `Release` folder
- the old data in `%APPDATA%\LmStudioCode` and `%APPDATA%\dev.local\lmstudio_code`

## Build

You need Flutter 3.50.4 or newer, and Visual Studio or its Build Tools with
"Desktop development with C++". Close the app before a release build.

In PowerShell, in this folder:

```powershell
flutter pub get
flutter analyze
flutter test
flutter build windows --release
powershell -ExecutionPolicy Bypass -File tool\build_single.ps1
```

The fourth makes the `Release` folder. The last packs it into
`dist\DATSCoding.exe`.

Most SQL Server tests are skipped unless `DATS_CODING_TEST_SQLSERVER` names a
server to use. They delete and create a database `app_test` there, so give them a
throwaway one:

```powershell
SqlLocalDB create dats_coding_test
$env:DATS_CODING_TEST_SQLSERVER = '(localdb)\dats_coding_test'
flutter test
SqlLocalDB stop dats_coding_test
SqlLocalDB delete dats_coding_test
```

For a new version, raise `version` in `pubspec.yaml` and add an entry to
[`CHANGELOG.md`](CHANGELOG.md). A test checks that they match.

## Code

- [`lib/main.dart`](lib/main.dart), [`lib/app_state.dart`](lib/app_state.dart):
  the start, and the open folder, chats, and files
- [`lib/core`](lib/core): everything without a window
  - `agent.dart`, `lm_client.dart`, `tools.dart`: local chats
  - `activity.dart`: what a chat is doing while it works
  - `claude_chat.dart`, `claude_program.dart`: Claude chats
  - `workspace.dart`: access to the project's folders
  - `command.dart`, `background.dart`, `build_commands.dart`: running commands, ones
    that keep running, and the command list
  - `images.dart`, `clipboard.dart`: images in chats
  - `chat_file.dart`, `git_ignore.dart`: saved chats (the first one describes the
    file), and keeping them out of git
  - `explorer.dart`: opens File Explorer
  - `memory.dart`, `settings.dart`, `settings_file.dart`: memory and settings
  - `old_data.dart`: brings the data over from the old name
  - [`db`](lib/core/db): databases. `sql_check.dart` decides what runs without
    asking, `postgres.dart` uses the `postgres` package, and `sql_server.dart` the
    client in Windows, through a hidden PowerShell
- [`lib/ui`](lib/ui): the window
  - `home.dart`, `chat.dart`, `tool_card.dart`: the main window, chats, questions
  - `databases_dialog.dart`, `database_picker.dart`: the database connections, and
    the choice below the message box
  - `image_view.dart`: the image viewer
  - `editor.dart` and `code_*.dart`: file tabs and the code editor, on top of the
    `flutter_code_editor` package
- [`windows_single`](windows_single),
  [`tool/build_single.ps1`](tool/build_single.ps1): the single-file version
- [`test`](test): tests against stand-ins for LM Studio,
  Claude Code, and PostgreSQL

## Credits

- **Wade Broyles, [Digital Asset Tracking Systems Inc.](https://www.datsgps.com)**:
  idea, direction, and testing
- **Claude, by Anthropic**: wrote the code with Wade
- **[flutter_code_editor](https://github.com/akvelon/flutter-code-editor), by
  Akvelon Inc.**: the code editor. It is based on code by Bertrand Bevillard. The
  app adds its own text box, line numbers, and undo.

## Trademarks

DATS Coding is an independent app. Microsoft and SQL Server are trademarks of the
Microsoft group of companies. Postgres and PostgreSQL are trademarks or registered
trademarks of the PostgreSQL Community Association of Canada. LM Studio, Claude,
Flutter and other names belong to their respective owners. DATS Coding is not
affiliated with or endorsed by any of them or by Anthropic.

## License

DATS Coding is under the [MIT License](LICENSE).

The packages that it uses keep their own licenses. **Settings**, **About**, **Open
source licenses** lists them. Nearly all are BSD, MIT, or Apache 2.0. One,
[autotrie](https://pub.dev/packages/autotrie), is under the Mozilla Public License
2.0 and is used unchanged. [`THIRD_PARTY_NOTICES.txt`](THIRD_PARTY_NOTICES.txt)
covers other parts, such as the icon font and the Visual C++ runtime.
