# Send to EC Pad

A Chrome button that sends the deck or document you are looking at into an EC Pad project as a PDF. Click it, and EC Pad opens and asks which project to add the PDF to.

## What it works on

- **Google Slides, Docs and Sheets** you can open while signed in. It downloads Google's own PDF export.
- **Claude decks** (`claude.ai/artifact/…`). It presses the deck's Download › **PDF (.pdf)** and the **Download** button of the quality dialog for you. Claude then asks “Let this artifact download a file?”: click **Save file**. If the button shows `…` and nothing happens, choose Download › PDF (.pdf) yourself; the next PDF from Claude in the following 3 minutes goes to EC Pad.
- **Any web page that is a PDF** (a link ending in `.pdf`).

Anything else shows `?` on the button.

## Install

```sh
bash chrome-extension/install.sh
```

This copies the extension and its small helper to `~/Library/Application Support/EC Pad Send/` and tells Chrome where the helper is. Then, once:

1. Open `chrome://extensions`.
2. Turn on Developer mode.
3. Click Load unpacked and choose `~/Library/Application Support/EC Pad Send/extension` (in the file dialog, ⇧⌘G lets you paste the path).

Run `install.sh` again after pulling changes, then click the extension's reload button on `chrome://extensions`.

## Use

Click the toolbar button, or press ⌥⇧E. The button shows `…` while it works, `✓` when EC Pad has the file, and `!` if something went wrong (hover over it to read why). EC Pad then asks which project the PDF goes in.

## Where things go

- PDFs from Google and PDF links: `~/Downloads/EC Pad/`. Claude deck PDFs land wherever Chrome saves downloads.
- The helper's log, one line per send: `~/Library/Logs/ECPadSend.log`.

The helper only opens PDFs inside your home folder, up to 200 MB.

## Uninstall

1. Remove the extension on `chrome://extensions`.
2. Delete these two:
   - `~/Library/Application Support/EC Pad Send/`
   - `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.eddie.ecpad.send.json`

## Tests

```sh
node --test chrome-extension/test/
/usr/bin/python3 -m unittest discover -s chrome-extension/test -p 'host_test.py' -v
bash chrome-extension/test/install_test.sh
```
