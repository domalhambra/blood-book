# BloodBook

A Mac notebook that finds or starts a note from one box, and writes down what you say or what your Mac plays. It labels who is speaking, and you click a name to change it.
You highlight what matters, copy it as a quote, or send it to Notion. The recording controls sit in one small capsule, which you can drag out of the window so that it floats over other apps and shows the words as they come. You can also hold Option-Space in any app to dictate straight to the cursor, with a copy kept in today's note when there is nowhere to type.

It is a personal experiment, for English, on one Mac. The window and the logic are in [Blood](https://github.com/anomalyco/blood) 0.0.22. Objective-C handles Apple's text editor and sound, Swift says who is speaking, and Python runs the larger speech model. Sound is turned into text on the Mac.

Notes are plain Markdown files in `~/Documents/Notebook`.

## Building

It needs macOS 14.4 or later on Apple silicon, Blood 0.0.22, Swift 6.2, and:

- A copy of [whisper.blood](https://github.com/Heman10x-NGU/whisper.blood) with a `listen` command, in `~/Developer/whisper.blood` or where `WHISPER_BLOOD` points. That command is an addition of ours and is not in the original.
- Python with `mlx-whisper`, and `mlx-community/whisper-large-v3-turbo` already downloaded. Without it, the quick transcript is not corrected.
- The Sortformer model that [FluidAudio](https://github.com/FluidInference/FluidAudio) downloads. Without it, speakers are not labeled.

Then:

    ./check.sh          # the tests and every other check
    ./build.sh          # makes build/BloodBook.app

`docs/how-it-works.md` explains how it fits together, and `AGENTS.md` has the rules for changing it. The icon is drawn in `assets/icon.svg`.

This repository never holds notes, word lists, transcripts or recordings.

## Sending quotes to Notion

Optional. It adds a quote to a Notion database with the properties Title, Status and Who, and only when you press Return on it.

1. In Notion's developer portal, make a connection with an API token, and give it access to that one database.
2. Save the token in the Keychain as `notebook-notion-token`.
3. Tell the app which data source to use: `defaults write local.voice-notebook inspiration DATA_SOURCE_ID`

## License

MIT. The speech and speaker models have their own licenses and are not included.
