# Voice notebook

A Mac notebook that finds or starts a note from one box, and writes down what you say or what your Mac plays. It labels who is speaking, and you click a name to change it.
Written in Blood 0.0.22, with a small Objective-C bridge to Apple's text editor.

Notes are plain Markdown files in `~/Documents/Notebook`.

    blood check && blood test
    ./build.sh          # makes build/Notebook.app

This repository never holds notes, word lists, transcripts or recordings.

## Sending quotes to Notion

Optional. It adds a quote to a Notion database with the properties Title, Status and Who, and only when you press Return on it.

1. In Notion's developer portal, make a connection with an API token, and give it access to that one database.
2. Save the token in the Keychain as `notebook-notion-token`.
3. Tell the app which data source to use: `defaults write local.voice-notebook inspiration DATA_SOURCE_ID`
