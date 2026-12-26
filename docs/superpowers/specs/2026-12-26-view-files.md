# View files on the iPhone

Tapping a file path in a chat opens that file on the phone. `open <file>` in a terminal session started from the
iPhone opens it on the phone too.

## Mac

- `GET /v1/chats/<chat>/file?path=<as written>&base=<folder of the file being read>` answers with the raw bytes
  (`FileView.Header.kind: file`) or a `FolderListing` as JSON (`kind: folder`). 50 MB at most. Reading happens off the
  server's queue. Every request goes to the audit log as `view-file`, with refusals.
- Path lookup (`FileAccess`): absolute and `~/` as they are; relative ones against `base`, the folders the chat worked
  in (newest first), then the newest absolute path in the chat that ends with them.
- What a phone may read: anything inside the folders the chat worked in, and files and folders (with what is in them)
  whose full path appears in that chat. The home folder, the folders above it and `~/Library` never count as such a
  folder. Symlinks are followed before the check.
- Never: `.env` files, SSH / GPG / cloud credentials, keychains, private keys (by content), Session Watch's own data
  (except uploads and terminal sessions). Folder listings leave them out.
- File tools (`Read`, `Edit`, `Write`, …) carry the full path in `ChatMessage.path`; the text stays the short name.

## `open` in a terminal session

- Only in sessions started from the iPhone, and only in zsh (the macOS default). A function shadows `open`, installed
  through a private `ZDOTDIR` whose `.zshenv` hands over to the user's own files at once.
- All arguments existing files or folders → noted in `<run>.open`, which shows as an "Opened …" row. Flags, URLs, apps
  and missing files go to `/usr/bin/open`. `command open x` always opens on the Mac.
- A row that arrives while the session is on screen opens the viewer by itself; otherwise it waits to be tapped.

## iPhone

- `FileLinks` (WatchProtocol) finds paths in replies, inline code, code blocks and markdown links, with `:42` / `#L42`.
- `FileViewer`: markdown rendered (or source), text with line numbers, folders as a list, the rest in Quick Look.
  Share button. The temporary copy is deleted when the viewer closes.
- Older Macs answer 404 "Not found", shown as "update Session Watch on the Mac". No protocol bump.
