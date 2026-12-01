<p align="center">
  <img src="docs/images/app-icon.png" width="128" height="128" alt="Almanac app icon">
</p>

<h1 align="center">Almanac</h1>

<p align="center">
  <strong>Ask anything. No internet needed.</strong><br>
  A private AI assistant for your Mac that answers from a library you keep on your own disk, and shows you where every answer came from.
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-dark.jpg">
    <img src="docs/images/hero-light.jpg" alt="Almanac answering a question about dehydration, with numbered sources and the original article open beside the answer" width="100%">
  </picture>
</p>

<p align="center">
  <a href="#get-almanac">Get Almanac</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#features">Features</a> ·
  <a href="#getting-started">Getting started</a> ·
  <a href="#faq">FAQ</a>
</p>

---

## Knowledge that stays with you

Almanac puts a capable AI and a shelf of reference books on your Mac, and neither one needs the internet. Download Wikipedia, a medical encyclopedia, repair guides, a travel guide and maps once. After that you can ask questions on a plane, at the cottage, or when the power and the network are both out.

Everything happens on your Mac. Nothing you ask leaves it, there's no account to create, and there's nothing to pay.

## How it works

1. **Pick a model.** Almanac downloads an AI model that runs entirely on your Mac.
2. **Fill your Library.** Choose the collections you want: Wikipedia, WikiMed, iFixit, Wikivoyage, maps.
3. **Ask anything.** Almanac looks things up in your Library, writes an answer in plain language, and numbers its sources so you can check them.

## Features

### Answers you can check

Almanac searches your Library before it answers. The facts it uses are marked with small numbers, and the sources are listed under each answer. Click one to open the article beside your chat, scrolled to the passage and highlighted.

<p align="center"><img src="docs/images/answer.jpg" alt="An answer with numbered citations and source chips underneath" width="100%"></p>

### A library that lives on your Mac

Browse everything you've downloaded like a reading app. Search across every collection at once, jump to a random article, or find text on a page. Every article has an **Ask about this article** button that starts a chat about it.

<p align="center"><img src="docs/images/library-home.jpg" alt="Library home with a featured article and the collections on this Mac" width="100%"></p>

<p align="center"><img src="docs/images/library-article.jpg" alt="Reading a Wikipedia article in Almanac, with its contents alongside" width="100%"></p>

Wikipedia comes in 34 languages, each as text only or with images, and Almanac suggests the one your Mac is set to. Sizes below are for English.

| Collection | What's inside | Size |
|---|---|---|
| **Wikipedia** · Top 100 articles | A small sample for trying Almanac | 365 MB |
| **Wikipedia** · Text only | All of English Wikipedia, without pictures | 52.7 GB |
| **Wikipedia** · With images | All of English Wikipedia, with pictures | 127 GB |
| **WikiMed** | Medicine and health | 174 MB |
| **Wikivoyage** | The collaborative travel guide | 1.1 GB |
| **iFixit** | Repair guides | 3.6 GB |

### Maps that work offline

Download a map once, then pan, zoom and search places with no connection. Pick any place to read its article or ask Almanac about it.

<p align="center"><img src="docs/images/maps.jpg" alt="An offline map of Toronto with a place card offering Read article and Ask about it" width="100%"></p>

Start with the world overview, then add the places you need. Almanac suggests the region your Mac is set to; the rest are under **More regions**.

| Map | Detail | Size |
|---|---|---|
| World | Countries, cities and main roads | 564 MB |
| 240+ regions worldwide | Countries, US states, Canadian provinces, Australian states and regions of large countries, most at street level (for example Southern Ontario, 622 MB, or Greater Toronto, 109 MB) | 0.1–1.7 GB each |

### It remembers what matters to you

Tell Almanac where you live, what you eat or which units you prefer, and it keeps that in mind in every chat. You can see everything it remembers in Settings, add to it, or forget it all with one click. Memories never leave your Mac.

### Your choice of model

Start with a fast model that runs well on any supported Mac, or step up to a larger one if your Mac has the memory for it. Almanac suggests the best fit for your Mac, and you can switch any time.

<table>
  <tr>
    <td width="50%"><img src="docs/images/settings-models.jpg" alt="Choosing a model in Settings"></td>
    <td width="50%"><img src="docs/images/settings-memory.jpg" alt="The things Almanac remembers, in Settings"></td>
  </tr>
</table>

| Model | Download | Best for |
|---|---|---|
| Qwen3.5 9B | 6.0 GB | Any Mac with 16 GB |
| Gemma 4 12B | 6.8 GB | Any Mac with 16 GB |
| Gemma 4 26B A4B | 15.4 GB | Macs with 24 GB or more |
| Qwen3.6 35B-A3B | 20.4 GB | Macs with 32 GB or more |

### Built for the Mac

Almanac is a native Mac app with light and dark appearances, keyboard shortcuts throughout, and quiet, considered motion. Your chats are saved, titled for you and searchable, and downloads keep going in the background while you chat.

<p align="center"><img src="docs/images/maps-dark.jpg" alt="Almanac in dark mode showing an offline map" width="100%"></p>

## Getting started

### Get Almanac

**[Download Almanac](https://github.com/MaxMusing/almanac/releases/latest/download/Almanac.dmg)** (Apple silicon, macOS 14 or later).

Open the downloaded file and drag Almanac into your Applications folder.

### Opening Almanac the first time

Almanac isn't notarized by Apple (it's a free, open-source app without a paid Apple developer account), so macOS asks you to confirm once:

- **macOS 15 Sequoia and later:** double-click Almanac. When macOS says it can't verify it, click **Done** (not Move to Trash). Open **System Settings › Privacy & Security**, scroll to **Security** and click **Open Anyway** next to the message about Almanac (it's there for about an hour after you tried to open it). Enter your login password, then click **Open Anyway** in the dialog.
- **macOS 14 Sonoma:** Control-click (or right-click) Almanac in Applications, choose **Open**, then click **Open**.

You only do this once; updates install without asking again. (Comfortable in Terminal? `xattr -dr com.apple.quarantine /Applications/Almanac.app` does the same.)

### First launch

Almanac walks you through two quick steps:

1. **Choose your model.** Almanac recommends one for your Mac. The others are under **Other models**.
2. **Choose your Library.** Pick a language (Almanac suggests yours) and a Wikipedia edition, then add any extras and maps you like. Not sure? Start with **Top 100 articles** (English). It's small, and you can add the full Wikipedia later.

Click **Start chatting**. Downloads run in the background, and Almanac shows how much free space you have before you commit to anything big.

<p align="center"><img src="docs/images/onboarding.jpg" alt="Choosing a model on first launch" width="80%"></p>

### Asking questions

Type into **Ask anything** and press Return. Almanac looks things up in your Library when your question needs it, and simply chats when it doesn't.

- Click a numbered source to read the original passage in the reader beside your chat.
- **Stop** (⌘.) ends an answer early, and **Regenerate** (⇧⌘R) writes a fresh one.
- **Copy Last Answer** (⇧⌘C) puts the latest answer on your clipboard.
- Right-click a chat in the sidebar to rename or delete it.

### Browsing the Library and maps

Click **Library** in the sidebar, or press ⇧⌘F to jump straight to search. Home (⇧⌘H) returns to the Library front page, and Back and Forward work like a browser (⌘[ and ⌘]). Press ⇧⌘M for maps. Add more collections and maps any time from **Settings → Library**.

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
| Maps | ⇧⌘M |
| Find in article | ⌘F, then ⌘G / ⇧⌘G |

## Privacy

- **Everything runs on your Mac.** The AI model, the search and your Library all live on your disk.
- **Nothing you ask leaves it.** Your chats and memories are stored locally and are never uploaded.
- **No account, no tracking, no analytics.**
- **Online only when you choose.** Almanac uses the internet only to download models (from Hugging Face), Library collections (from Kiwix) and maps (from GitHub: map packs from release-assets.githubusercontent.com, map fonts from raw.githubusercontent.com), and to check for updates. Almanac looks for a new version once a day at github.com, and updates download from GitHub's file server (release-assets.githubusercontent.com). If you leave **Update Library automatically** on, it also fetches new editions in the background when you're online. You can turn either off in **Settings → Library**.

## Requirements

- A Mac with Apple silicon (M1 or later)
- 16 GB of memory or more. 24 to 32 GB unlocks the larger models.
- macOS 14 Sonoma or later
- Free disk space for what you download, from about 7 GB for a small model and a sample Library to more than 150 GB for the full Wikipedia with images

## FAQ

**Does it really work with no internet?**
Yes. Once your model and Library are downloaded, you can turn off Wi-Fi and everything keeps working, including maps.

**How accurate are the answers?**
Almanac answers from your Library and cites it, so you can always check the source. Like any AI, it can make mistakes, so check anything important, especially medical information.

**Which Wikipedia should I get?**
**Top 100 articles** to try Almanac. **Text only** if you want all of Wikipedia and care about disk space. **With images** if you have plenty of room.

**Can I use an Intel Mac?**
No. Almanac needs Apple silicon to run the AI model at a usable speed.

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
