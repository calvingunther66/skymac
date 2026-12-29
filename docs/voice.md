# The natural voice

skymac can read its answers with [Pocket TTS](https://huggingface.co/kyutai/pocket-tts), Kyutai's English model with 100 million
parameters, in place of macOS's own voice. It runs on this Mac, through [FluidAudio](https://github.com/FluidInference/FluidAudio)
0.18.8 and Core ML, mostly on the Neural Engine. No text leaves the Mac for it.

## What is downloaded

Nothing, until you click **Download** under **Voice and Shortcuts**. It then gets 307 MB from Hugging Face,
`FluidInference/pocket-tts-coreml`, at commit `c2e998e269e4d4b51f74061faddb8450cd8f9a9a`: the two models, their tables and twelve voices.
They go to `~/Library/Application Support/io.github.calvingunther66.skymac/Voice/`, never into the repository or the app.
**Remove Voice** deletes them.

Each file's size and SHA-256 are in [the source](../Sources/SkymacApp/VoiceManifest.swift). A file that does not match is not kept. They are
checked again before each load. The request is a plain one, without cookies or headers of skymac's own. A cancelled or broken
download keeps the files that are complete and starts the others again. The library is told to stay offline.

## How it behaves

- The voices are michael, alba, jane, eve, anna, vera, mary, george, charles, paul, marius and Stuart. Michael is used until you
  choose. **macOS's own voice** is one of the choices too.
- Text is made sentence by sentence, long sentences in parts of at most 100 characters. Each plays once all of it is made, while the
  next is made.
- macOS's voice takes over if the files are not there, if no sound has been made within about a second, if the first part is not
  made within three, or if the model fails, stalls or stops at its length limit. Part way through, it goes on from the first part
  that was not played.
- The model is loaded when you turn to skymac, and let go after two minutes without speech or when macOS is short of memory.
- Before it is read, Markdown marks and emoji are left out, a web address is shortened to its site and a path to its last name,
  and `%` and some units are written as words. Amounts in dollars and numbers of 1,000 and more that are written with separators are
  spelled out, since the model reads their digits as other numbers. What cannot be told for sure, such as `$5M` or a range, is left
  as it is.

## Licence and credit

Pocket TTS is by [Kyutai](https://kyutai.org), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The Core ML conversion is by
[FluidInference](https://huggingface.co/FluidInference/pocket-tts-coreml). See [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).

## Limits

- English only.
- The first load after a download, or after a macOS update, can take much longer than later ones. macOS's voice speaks meanwhile.
- A long number or an unusual word can come out wrong.
- A cancelled file starts again from its beginning, and the largest is 170 MB.

## What was tested

Without the model and without sound: the order and the one end of each thing said, silence, taking over, unloading, the download
with a pretended loader and one request to a server on this Mac, the text preparation and the search for the settings rows.

With the model, on an A18 Pro Mac with 8 GB, into files that were not played: loading took 6.9 s the first time and 0.5 s after that,
the first part of an answer was ready after 0.5 s, and 22 s of speech was made in 4.8 s. macOS's speech recognition got every
sentence back from the files, "$1,249.99" and "1,249 files" too. Samples of all twelve voices were listened to before Michael was
chosen. The download by the app itself was not tried. Run that test with:

```
SKYMAC_VOICE_TEST=1 SKYMAC_VOICE_FILES=<folder with Models/pocket-tts> scripts/test.sh --filter VoiceLiveTests
```
