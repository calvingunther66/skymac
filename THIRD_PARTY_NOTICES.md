# Third-party notices

skymac contains code from the projects below. Each part stays under its original licence.

## DeskDive

https://github.com/lymvista/DeskDive, from the fork https://github.com/calvingunther66/deskdive at commit
`853bd45`. MIT OR Apache-2.0; skymac uses it under the MIT licence.

| In skymac | From | Changes |
|---|---|---|
| `Sources/SkymacApp/App.swift` | `macos/DeskDive/App.swift` | Listens in-process; menu bar item, permissions and dry-run windows; no feed mode |
| `Sources/SkymacApp/VoiceModel.swift`, `VoiceView.swift` | `macos/DeskDive/`, same names | Typing; no feed or wake phrase |
| `Sources/SkymacApp/Claude.swift`, `Settings.swift`, `Intents.swift` | `macos/DeskDive/`, same names | Names and default shortcut; requests go to Claude Code in the background |
| `Sources/SkymacMCP/Server.swift` | `src/mcp.rs` | New code; the instructions follow DeskDive's |
| `Sources/SkymacSenses/SpeechSession.swift` | `src/models/speech/apple.swift` | A Swift interface instead of a C one |
| `Sources/SkymacSenses/Utterance.swift`, `Listener.swift` | `src/listen.rs` | Rewritten in Swift; no wake phrase |
| `Tests/SkymacSensesTests/UtteranceTests.swift` | `src/listen.rs` | Rewritten in Swift |
| `Resources/Info.plist`, `Resources/AppIcon.icon/icon.json`, `scripts/build-app.sh` | `macos/DeskDive/`, `scripts/macos-app.sh` | Names, drawing and build steps |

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
