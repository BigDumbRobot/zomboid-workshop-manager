# Zomboid Workshop Manager

A macOS app for **publishing and updating Project Zomboid mods on the Steam Workshop without opening the game**. It works with the projects you already have in `~/Zomboid/Workshop`, uses the same files the game does (`workshop.txt`, `preview.png`, `Contents/`), and keeps your Workshop page text in sync with Steam.

## Why

The in-game uploader means launching the game, digging through menus, and hoping the upload worked. It also has problems that are easy to miss:

- **Page edits made on the Steam website get lost.** The game uploads the title, description, tags and visibility from `workshop.txt` every time. If you fixed your description on the website, your next upload quietly undoes it.
- **"Workshop ID / Mod ID" lines pile up.** The game adds those lines to the end of your description on every upload. If they ever get copied back into `workshop.txt`, every upload adds another copy.
- **You can't see what you're about to upload.** Nothing tells you which files differ from what's on Steam, which is also why players get kicked with checksum errors when your local copy and the Workshop don't match.

## What it does

- **Publish new items.** Creates the Workshop item, writes the new id into `workshop.txt`, and uploads.
- **Update existing items** from a top bar that stays in place while you scroll. **Upload to Steam** is only active when files differ from the latest upload, meaning `Contents/` or the preview image. Changes to `workshop.txt` don't count, because page sync handles those. The preview image and GIF buttons are in the top bar too.
- **Required items:** reads `require=` from each `mod.info`, matches the mod ids to your other projects' Workshop ids and shows which aren't set as required items on Steam yet, with a button to add them. An upload warns about any that are missing.
- **GIF Maker text and stills:** add text over the scene (position, size, colour, bold, outline). It's drawn into every frame. **Save Frame…** saves the frame that's showing as a PNG. **Use Frame as Preview and Poster** saves it as `preview.png` (512×512) and as `poster.png` (256×256) next to each `mod.info`, with `poster=poster.png`.
- **Sharp GIF Maker exports:** GIFs up to 1024×1024, and PNG frames up to 2048×2048 (Frame size, 1024 by default). Every frame is drawn at twice its size and scaled down, for clean edges.
- **Steam size check for images:** Steam takes PNG, JPG or GIF files under 1 MB. Before a gallery send or an upload, any image that's too big is held back with two fixes: **Reduce Size** (fewer pixels) or **Reduce Quality** (more JPG compression, or fewer frames for a GIF, with the same length). The app makes a smaller copy and leaves your original alone.
- **Guided uploads.** Every check runs again when you click upload. If anything fails, the app says why and how to fix it, and you can't upload until it's fixed. Every upload also sends `workshop.txt`. If it differs from the Steam page, you first choose the `workshop.txt` or Steam version of each field (or one side for everything). Where you choose Steam's, `workshop.txt` is backed up and updated once you confirm, just before the upload. You then confirm the list of files and page changes. If you haven't written change notes, it then asks if you want to add some. Nothing is sent if the list of files, the page or the check results change after you confirm. A first publish doesn't ask; its note is "First upload" unless you wrote one.
- **Edit the page:** title, description (Steam BBCode) with a live preview next to it styled like the Workshop page, tags from the game's own tag list, visibility, and preview image. Saved to `workshop.txt`, then sent to Steam.
- **Extra images and YouTube videos** for the page's gallery, under the main preview. The app shows what's on Steam now. You can queue images to add, YouTube links to add (watch, youtu.be, shorts and embed links, or a bare video id) and entries to remove, and change the order with the arrows on each one, then send them in one step. Steam can only add new entries at the end, so to reorder, the app takes off everything from the first entry that moves and adds those entries back in the new order. Images are downloaded from Steam first and uploaded again under their original file names. They're sent on their own, not with uploads, and `workshop.txt` isn't changed, because it has no place for them. Nothing is sent if the list on Steam changed after you reviewed it. Afterwards the app reads the page back to confirm.
- **Check before upload** with the same rules the game uses: preview size and dimensions, the folder layout in `Contents/`, `mod.info` ids, map folders, and blocked file types.
- **Show changed files.** Compares `Contents/` and the preview image with the latest Steam upload, file by file. It compares the open project again whenever you select it or switch back to the app.
- **Keep the page in sync, both ways.** Every 10 minutes it compares the title, visibility, tags and description in `workshop.txt` with the live Steam page. It remembers the last synced version of each field, so it can tell whether a field was edited on Steam, edited locally (unsaved edits count), or both. **Send to Steam** is under the description and **Update workshop.txt from Steam** is under the preview. Each turns orange when it has something to sync. Title, visibility and tags also get their own buttons when they differ.
- **Review, confirm, verify.** Every sync first reads Steam again and lists exactly what will change, with a tick box for each field. Fields edited in both places are never ticked for you by the main buttons. If anything changes while you review, nothing is saved or sent. Afterwards it reads the result back and lists what was confirmed, or says what could not be. When the page changes on Steam you get a Mac notification, and an upload asks which version to use before it overwrites anything.
- **Keeps the ID lines right.** Every upload or page update puts one copy of the Workshop ID, Mod ID and Map Folder lines at the bottom of the description, then reads the page back from Steam to check them. They are also checked when you save and every 10 minutes. If they are missing, wrong, repeated or not at the bottom, you get a notification and a **Fix ID Lines on Steam** button under the preview, which changes nothing else. Any other page sync fixes them too. This item's ID lines are never saved in `workshop.txt`.
- **Stats for every mod:** subscribers, lifetime subscribers, views, favorites, comments and votes, with 1-day and 7-day change and a graph over time. A small subscriber sparkline sits next to each mod in the list. The app records one snapshot per day, whenever it checks Steam, in `~/Library/Application Support/Zomboid Workshop Manager/history.json`. Field names match the Steam Web API (`subs`, `life_subs`, `views`, `favs`, `life_favs`, `up`, `down`, `comments`).
- **Upload history.** Steam doesn't let apps read past change notes, so the app keeps its own log of every upload: the date, the change note, the files that changed and the page fields that changed. It's saved in `~/Library/Application Support/Zomboid Workshop Manager/uploads.json` and shown under Change Notes, with **Reuse Note** to copy an old note.
- **New-comment notifications.** When a mod's comment count goes up, you get a Mac notification. Clicking it opens the comments on Steam. A **Comments** button next to **Open on Steam** opens them too.
- Backs up `workshop.txt` before every change, to `~/Library/Application Support/Zomboid Workshop Manager/backups/`.
- Stays in the menu bar after you close the window, so the sync checks keep running. Optionally opens at login.

## Requirements

- macOS 14 or later
- Project Zomboid installed through Steam. The app uses the Steam library (`libsteam_api.dylib`) that ships with the game.
- The Steam client running and logged in as the account that owns your Workshop items
- Xcode or the Xcode Command Line Tools to build

## Build and install

```bash
git clone https://github.com/lilPZmods/zomboid-workshop-manager.git
cd zomboid-workshop-manager
./build.sh        # builds and copies the app to /Applications
```

If your game or projects aren't in the default locations, change them in **Zomboid Workshop Manager → Settings**.

## How it talks to Steam

Each Steam action (checking pages, uploading, downloading, creating, deleting) runs in a short-lived helper process: the app runs its own executable with `--steam <operation>`. The helper loads the game's Steam library, does one job and exits. Steam shows you as "in Project Zomboid" only for those few seconds, and a Steam problem can't crash the app. You can run the helper yourself:

```bash
"/Applications/Zomboid Workshop Manager.app/Contents/MacOS/Zomboid Workshop Manager" --steam query <workshop id>
```

Uploads make the same Steamworks calls in the same order as the game's uploader (`zombie.core.znet.SteamWorkshop`): title, description with the ID lines added, visibility, tags, content folder, preview, then the change note.

## Links from other apps

After every successful upload the app posts the macOS distributed notification `io.github.lilpzmods.zomboid-workshop.uploaded` (object: the Workshop id). Zomboid Server Monitor listens for it and checks the server's mods right away.

`zomboid-workshop-manager://item/<workshop id>` opens the app on that project. [Zomboid Server Monitor](https://github.com/lilPZmods/zomboid-server-monitor) uses this link for its "Upload" fix.

## License

MIT. See [LICENSE](LICENSE).

Project Zomboid is a trademark of The Indie Stone. Steam and the Steam Workshop are trademarks of Valve Corporation. This project isn't affiliated with either.
