# The recorder

Records the screen, the text on it, clicks and shortcuts, and shows them in the timeline, the search and the dashboard. It is part of the
Skymac app: `RecorderHost` (`UI/RecorderHost.swift`) starts and stops it, and `Sources/SkymacApp` holds its menu. It began as a fork of
[Retrace](https://github.com/haseab/retrace) (MIT, see [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md)).

| Folder | Module | Does |
|---|---|---|
| `Capture` | `RecorderCapture` | Pictures of the screen, window and page names, [clicks and keys](Capture/Input/AGENTS.md) |
| `Processing` | `RecorderProcessing` | Text recognition, redaction, the queue, optional AI descriptions |
| `Read`, `ReadHelper` | `RecorderRead`, `skymac-read` | The text recognition call, and the helper process that makes it for the queue |
| `Storage` | `RecorderStorage` | Video files, recovery after a crash |
| `Database` | `RecorderDatabase` | SQLite tables and their migrations |
| `Search` | `RecorderSearch` | Words, meaning, questions |
| `Export` | `RecorderExport` | Clicks with their pictures as training data, behind the privacy rules |
| `Migration`, `Archive` | same names | Import from other recorders; smaller old recordings |
| `Core` | `RecorderCore` | Joins the parts above |
| `UI` | `Recorder` | The windows, the settings, `RecorderHost` |
| `UI/Restart`, `UI/RestartHelper` | `RecorderRestart`, `skymac-restart` | Starts skymac again after a crash |
| `CommandLine` | `skymac-history` | Search, indexing and export from a terminal |
| `ScreenImage` | `ScreenImage` | Screenshot calls that the macOS 27 SDK no longer declares |
| `Vendors` | `CLlama`, `CWhisper` | llama.cpp and whisper.cpp, built in advance |

## When it works

New screens are read at once. Screens that are more than 10 minutes behind, and the activity labels, wait until the Mac is on power or has been
left alone for 5 minutes, and never run in Low Power Mode, when hot, short of memory or low on battery. The dashboard's system monitor says so.

## Rules

- **One writer.** Only one program may write to a history. `RecorderHost` holds `/tmp/io.retrace.app.instance.lock`, which older builds take too.
- **The history keeps its place and names** (`~/Library/Application Support/Retrace/retrace.db`), so nothing has to be moved and other tools
  still find it.
- **What was typed is never read**, only how much. When a privacy check cannot be made, a click is marked and stays out of answers and exports.
- A failed read is never proof that a recording is gone. Nothing is deleted on that ground.
- Tests use folders of their own, never the real history.
- Views take their colours, sizes and fonts from `UI/Components/AppTheme.swift`, which follows [the design](../design/README.md), and their
  icons from `RecorderSymbol`. History is cool: orange belongs to the cursor.

## The libraries

Both hold ggml 0.9.4 and are built for this Mac's processor with `BUILD_SHARED_LIBS=ON` and `GGML_METAL=ON`, whisper.cpp with `WHISPER_COREML=ON` too. After a
new build, copy the `.dylib` files and headers here, and replace the search paths in them, which point to the build folder:

```sh
install_name_tool -delete_rpath /old/path -add_rpath @loader_path lib.dylib && codesign --force --sign - lib.dylib
```

Otherwise the app would load a library from that folder, whoever put it there.
