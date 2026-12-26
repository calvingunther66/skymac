# Third-party notices

skymac contains code from the projects below. Each part stays under its original licence.

## DeskDive

https://github.com/lymvista/DeskDive, from the fork https://github.com/calvingunther66/deskdive at commit
`853bd45`. MIT OR Apache-2.0; skymac uses it under the MIT licence.

| In skymac | From | Changes |
|---|---|---|
| `Sources/SkymacApp/App.swift` | `macos/DeskDive/App.swift` | Listens in-process; menu bar item, permissions and dry-run windows; no feed mode |
| `Sources/SkymacLook/SkyCursor.swift`, `Resources/AppIcon.icon` | `src/overlay/macos/stage.m` | The arrow, redrawn in pixels |
| `Sources/SkymacApp/VoiceModel.swift`, `VoiceView.swift` | `macos/DeskDive/`, same names | Typing; no feed or wake phrase |
| `Sources/SkymacApp/Settings.swift`, `Intents.swift` | `macos/DeskDive/`, same names | Names and default shortcut; requests go to Claude Code in the background |
| `Sources/SkymacMCP/Server.swift` | `src/mcp.rs` | New code; the instructions follow DeskDive's |
| `Sources/SkymacSenses/SpeechSession.swift` | `src/models/speech/apple.swift` | A Swift interface instead of a C one |
| `Sources/SkymacSenses/Utterance.swift`, `Listener.swift` | `src/listen.rs` | Rewritten in Swift; no wake phrase |
| `Tests/SkymacSensesTests/UtteranceTests.swift` | `src/listen.rs` | Rewritten in Swift |
| `Resources/Info.plist`, `scripts/build-app.sh` | `macos/DeskDive/`, `scripts/macos-app.sh` | Names, drawing and build steps |

```
MIT License

Copyright (c) 2026 DeskDive contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Freefall

https://github.com/walidboulanouar/freefall, from the fork https://github.com/calvingunther66/freefall at commit
`88520b2`. `FreefallCore` and `FreefallClient` are linked unchanged. The rules in
`Sources/SkymacCore/Gate.swift` follow `src/freefall/safety/gate.py`, rewritten in Swift.

```
MIT License

Copyright (c) 2026 Freefall contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Skyfall

https://github.com/PycKamil/skyfall, from the fork https://github.com/calvingunther66/skyfall at commit
`57418fe`. The rules in `Sources/SkymacCore/Gate.swift` follow its `Safety.swift` and `SystemPrompts.swift`, rewritten.
`Sources/SkymacCore/QuickRules.swift` follows its `Grammar.swift`, `Phrasing.swift`, `URLs.swift` and `AppIndex.swift`, rewritten.

```
MIT License

Copyright (c) 2026 Kamil Pyć

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Retrace

https://github.com/haseab/retrace, from the fork https://github.com/calvingunther66/retrace at commit `afd4209`. All of `Recorder/`
comes from it, except what is listed here as new or from others. Modules, types and settings have new names; the app shell, the menu bar item, the
updater, the feedback form, the milestones and the first-run tour are gone; colours and fonts are skymac's; it runs inside Skymac. New are `UI/RecorderHost.swift`
(partly from `RetraceApp.swift`), `UI/RecordingControl.swift` (partly from `MenuBarManager.swift`), `UI/EarlierRecorder.swift`,
`Capture/Input/BoundedInputLookup.swift`, `Processing/SemanticIndexGate.swift` and `ScreenImage/`. The checks in `History.picture`
(`Sources/SkymacMemory/History.swift`) follow `ExportGate`.

The recorder uses swift-sqlcipher (https://github.com/skiptools/swift-sqlcipher, MIT, copyright (c) 2023-2025 Skip.tools and
copyright (c) 2014-2015 Stephen Celis), which holds SQLite, in the public domain, and SQLCipher, under the licence below; SwiftyChrono
(https://github.com/quire-io/SwiftyChrono, MIT, copyright (c) 2017 Quire); and, in `Recorder/Vendors`, llama.cpp and whisper.cpp with ggml
(https://github.com/ggml-org, MIT, copyright (c) 2023-2026 The ggml authors). The MIT text below is the same for all of them.

```
MIT License

Copyright (c) 2025 Retrace

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

```
Copyright (c) 2008-2023, ZETETIC LLC
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:
    * Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.
    * Redistributions in binary form must reproduce the above copyright
      notice, this list of conditions and the following disclaimer in the
      documentation and/or other materials provided with the distribution.
    * Neither the name of the ZETETIC LLC nor the
      names of its contributors may be used to endorse or promote products
      derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY ZETETIC LLC ''AS IS'' AND ANY
EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL ZETETIC LLC BE LIABLE FOR ANY
DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```
