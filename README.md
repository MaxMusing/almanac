<p align="center">
  <img src="docs/images/app-icon.png" width="128" height="128" alt="Almanac app icon">
</p>

<h1 align="center">Almanac</h1>

<p align="center">
  A Mac app that answers your questions from Wikipedia, medical guides, repair manuals and maps saved on your Mac, so it keeps working when the internet doesn't.
</p>

<p align="center">
  <img src="docs/images/hero.jpg" alt="Almanac answering a question about dehydration from its Library, with the source article open beside the answer" width="100%">
</p>

<p align="center">
  <a href="#get-almanac"><strong>Download for Mac</strong></a> ·
  <a href="#requirements">Requirements</a> ·
  <a href="#whats-in-the-library">What's in the Library</a> ·
  <a href="#getting-started">Getting started</a> ·
  <a href="#faq">FAQ</a>
</p>

---

## What it's for

Almanac is a reference shelf and someone to ask, in one app. You download a Library once, while you're online: Wikipedia, medical guides, repair manuals, travel guides and maps. After that, Almanac answers from it, with links to the articles it used, whether or not you have a connection.

- **The power or the network is out.** Ask how long food keeps in a fridge that's off, how to run a generator safely, or find your way on the map.
- **You're travelling.** On a long flight, or abroad with no data plan, you have travel guides, maps of where you're going and answers in your own language.
- **You're away from it all.** At the cabin, on the boat or in the RV, you have an encyclopedia, repair guides and a map of the area.
- **Someone's hurt or unwell.** A burn, a sprain or a fever at 2 a.m. Almanac answers in plain words from its medical guides. In an emergency, always call for help first if you can.
- **Something breaks.** Work through a repair step by step with iFixit guides, from a leaking tap to a cracked phone screen.

## Requirements

- A Mac with Apple silicon (M1 or later)
- 16 GB of memory or more. More memory lets you choose larger models.
- macOS 14 Sonoma or later
- Free disk space for what you download, from about 7 GB for a small model and a sample Library to more than 150 GB for the full Wikipedia with images

Intel Macs aren't supported: Almanac needs Apple silicon to answer at a usable speed.

## What's in the Library

| | What's inside | Size |
|---|---|---|
| **Wikipedia** | The whole encyclopedia in any of 34 languages: summaries (the opening of every article), text only or with images. Or start with a 100-article sample. | English: 14.4 GB summaries, 52.7 GB text only, 127 GB with images, 365 MB sample |
| **WikiMed** | Medicine, health and first aid | 1.0 GB |
| **iFixit** | Repair guides for devices, appliances and more | 3.6 GB |
| **Wikivoyage** | Travel guides for places around the world | 1.1 GB |
| **Know-how** | Low-tech building, water and power (Appropedia, energypedia and WikiCiv); repair, gardening, cooking and radio answers from Stack Exchange; Wikibooks; Wikisource, with the 1911 Britannica; and classic engineering and farming books from Project Gutenberg | 1.3 GB, 4.8 GB, 3.5 GB, 3.9 GB and 13 GB |
| **Maps** | 247 map regions, from a world overview to street-level countries, US states, Canadian provinces and more | World: 564 MB. Regions: 0.1–1.7 GB each |

Almanac suggests the Wikipedia language and map region your Mac is set to. Add or remove anything later in **Settings › Library** and **Settings › Maps**.

## Getting started

### Get Almanac

**[Download Almanac](https://github.com/MaxMusing/almanac/releases/latest/download/Almanac.dmg)** (Apple silicon, macOS 14 or later). It's free.

Open the downloaded file and drag Almanac into your Applications folder.

### Opening Almanac the first time

Almanac isn't notarized by Apple (it's a free, open-source app without a paid Apple developer account), so macOS asks you to confirm once:

- **macOS 15 Sequoia and later:** double-click Almanac. When macOS says it can't verify it, click **Done** (not Move to Trash). Open **System Settings › Privacy & Security**, scroll to **Security** and click **Open Anyway** next to the message about Almanac (it's there for about an hour after you tried to open it). Enter your login password, then click **Open Anyway** in the dialog.
- **macOS 14 Sonoma:** Control-click (or right-click) Almanac in Applications, choose **Open**, then click **Open**.

You only do this once; updates install without asking again. (Comfortable in Terminal? `xattr -dr com.apple.quarantine /Applications/Almanac.app` does the same.)

### First launch

Almanac asks two things:

1. **Choose your model.** Almanac recommends one for your Mac. The others are under **Other models**.
2. **Build your Library.** Almanac picks a Library for the space you have. Click **Customize** to change the language, the Wikipedia edition, extras and maps.

Click **Continue**. Downloads run in the background, most useful first, and you can start chatting while they finish. Almanac shows how much free space you have before you commit to anything big.

<p align="center"><img src="docs/images/onboarding.jpg" alt="Choosing a model on first launch" width="80%"></p>

## Using Almanac

### Ask a question

Type into **Ask anything** the way you'd say it, and press Return. Almanac searches your Library, reads the relevant articles and writes an answer. Click a numbered source to open the article beside your chat, with the passage highlighted.

<p align="center"><img src="docs/images/answer.jpg" alt="An answer about dehydration with numbered sources underneath" width="100%"></p>

- Add a photo with the photo button, or paste or drop one.
- Drop a PDF, Word document, text or Markdown file, RTF, web page or EPUB book to add it to **My files** and ask about it.
- **Stop** (⌘.) ends an answer early, and **Regenerate** (⇧⌘R) writes a fresh one.
- **Copy Last Answer** (⇧⌘C) puts the latest answer on your clipboard.
- Right-click a chat in the sidebar to rename or delete it.

### Read the Library

Click **Library** in the sidebar, or press ⇧⌘F to search every collection at once. Follow links between articles, or open a random one. Home (⇧⌘H) returns to the Library front page, and Back and Forward work like a browser (⌘[ and ⌘]). Any article can start a chat with **Ask about this article**.

<p align="center"><img src="docs/images/library-home.jpg" alt="Library home with a featured article and the collections on this Mac" width="100%"></p>

<p align="center"><img src="docs/images/library-article.jpg" alt="Reading a Wikipedia article in Almanac, with its contents alongside" width="100%"></p>

### Use the map

Click **Map** in the sidebar (⇧⌘M) to pan, zoom and search places across every region you've downloaded (⌘F). Pick a place to read about it or ask about it. With no maps yet, the Map offers the ones for your area.

<p align="center"><img src="docs/images/maps.jpg" alt="A street map of downtown Toronto in Almanac" width="100%"></p>

### Memory and models

Almanac remembers what you tell it about yourself, like where you live or which units you prefer; see and edit it in **Settings › Memory**. Your chats are saved and searchable (⌘K). You can switch models any time in **Settings › Models**.

<table>
  <tr>
    <td width="50%"><img src="docs/images/settings-models.jpg" alt="Choosing a model in Settings"></td>
    <td width="50%"><img src="docs/images/settings-memory.jpg" alt="The things Almanac remembers, in Settings"></td>
  </tr>
</table>

Almanac suggests one model for your Mac:

| Model | Download | Suggested for |
|---|---|---|
| Qwen3.5 9B | 6.0 GB | Macs with 16 to 24 GB |
| Qwen3.6 35B-A3B | 20.4 GB | Macs with 32 to 64 GB, and a faster choice on bigger Macs |
| Qwen3.5 122B-A10B | 69.6 GB | Macs with 96 GB or more |

### Copy Almanac to a drive, or install from one

To set up a Mac that has no internet: on a Mac that has Almanac, open **Settings › Library** and choose **Copy Almanac to a drive**. Pick an external drive and what to put on it; Almanac copies itself and your Library there, checking every file. Your chats, memory and My files are never copied.

On the other Mac, open **Install Almanac.dmg** on the drive, drag Almanac to Applications and open it. Choose **Install from this drive** (or **Have an Almanac drive?** on the first screen; once set up, **Settings › Library › Install from a drive**). Nothing is downloaded.

- The drive must be formatted as **exFAT** or **APFS** (Mac OS Extended works too). **FAT32 won't work**: it can't hold files of 4 GB or more. Reformat it in Disk Utility (that erases it).
- A copy that stops (cancelled, or the drive unplugged) carries on where it left off when you run it again.
- A drive made by Almanac has no download flag on the app, so it opens without the usual "Open Anyway" steps.
- Every file is checked as it's installed. Models and maps must match the hashes built into Almanac; Library files are checked against the drive's own list, which catches damage, not tampering, so use drives you trust.
- The other Mac needs Apple silicon, macOS 14 or later and 16 GB of memory, and must have been set up once already (a brand-new Mac needs the internet to finish setting up).

### Keyboard shortcuts

| Action | Shortcut |
|---|---|
| New chat | ⌘N |
| Search chats | ⌘K |
| Focus the message box | ⌘L |
| Show or hide the reader | ⌥⌘R |
| Stop answering | ⌘. |
| Regenerate | ⇧⌘R |
| Copy last answer | ⇧⌘C |
| Search the Library | ⇧⌘F |
| Library home | ⇧⌘H |
| Back / Forward | ⌘[ / ⌘] |
| Map | ⇧⌘M |
| Settings | ⌘, |
| Find in article | ⌘F, then ⌘G / ⇧⌘G |
| Search the map | ⌘F on the Map |

## Privacy

Nothing you ask leaves your Mac: no account, no analytics. Almanac goes online only when you choose to:

- to download models (from Hugging Face), Library collections (from Kiwix) and maps (map packs from release-assets.githubusercontent.com, map fonts from raw.githubusercontent.com);
- once a day, to look for a new version of Almanac at github.com (updates download from release-assets.githubusercontent.com) and to ask Kiwix (opds.library.kiwix.org) whether your Library has newer editions. With **Update Library automatically** on, newer editions download in the background; with it off, **Settings › Library** offers **Update** instead.

Turn these checks off in **Settings › Library** and **Settings › Updates**. Once your model and Library are downloaded, it's worth turning off Wi-Fi once to see everything still works before you need it.

## FAQ

**How accurate are the answers?**
Almanac answers from your Library and links the articles it used, so you can check. Like any AI, it can make mistakes, so check anything important, especially medical information.

**Which Wikipedia should I get?**
**Top 100 articles** to try Almanac. **Text only** if you want all of Wikipedia and care about disk space. **With images** if you have plenty of room.

**What does it cost?**
Nothing. Almanac is free and open source.

---

## For developers

Almanac is a native SwiftUI app. You only need to build it yourself if you want to work on it; to use it, [download it](#get-almanac). You need Xcode with its Metal toolchain and Homebrew. The Xcode GUI is never required.

```bash
git clone https://github.com/MaxMusing/almanac.git
cd almanac
make bootstrap   # tools, libraries and a tiny test Library
make run         # build and launch
make test        # unit tests
make lint        # formatting and design rules
```

Architecture, every make target, where data is stored, and the model and Library catalog are covered in **[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)**. Contributor rules are in [AGENTS.md](AGENTS.md). Keeping models, the Library and maps current is in [docs/MAINTAINING.md](docs/MAINTAINING.md).

## License

Almanac is licensed under the [GPL-3.0](LICENSE), as required by libkiwix. Map data © OpenStreetMap contributors, from Protomaps.

Found a security problem? Please report it privately: see [SECURITY.md](SECURITY.md).
