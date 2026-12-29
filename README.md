<p align="center">
  <img src="docs/lostarchivetv.gif" alt="LostArchiveTV Demo"/>
</p>

<h1 align="center">LostArchiveTV</h1>

<p align="center">
  <strong>Discover the Internet Archive in a TikTok-style experience</strong>
</p>

<p align="center">
  <a href="https://apps.apple.com/us/app/lostarchivetv/id6744857333"><img src="https://img.shields.io/badge/App_Store-Download-blue?style=flat-square&logo=apple" alt="Download on App Store"></a>
  <img src="https://img.shields.io/badge/License-MIT-green?style=flat-square" alt="MIT License">
  <img src="https://img.shields.io/badge/iOS-26.0+-orange?style=flat-square&logo=apple" alt="iOS 26.0+">
  <img src="https://img.shields.io/badge/iPhone_and_iPad-lightgrey?style=flat-square&logo=apple" alt="iPhone and iPad">
</p>

## ✨ Archive.org Meets Modern Interface

LostArchiveTV reimagines how we explore the vast [Internet Archive](https://archive.org) collection. Swipe through a curated stream of historical films, educational videos, and public domain treasures in a familiar, modern interface.

<p align="center">
  <table>
    <tr>
      <td align="center"><strong>🔄 Bidirectional</strong><br>Swipe up for new videos, down for history</td>
      <td align="center"><strong>✂️ Trim & Save</strong><br>Extract perfect clips to your Photos</td>
      <td align="center"><strong>🔍 Smart Search</strong><br>Find videos using natural language</td>
    </tr>
  </table>
</p>

## 🚀 Key Features

- **Swiping** - Up for the next video, down for the one before, in every feed
- **Preloading** - The videos next to the current one are loaded before you get there. The screen edge turns green when the next one is ready, also while the controls are hidden
- **Loading Animations** - Six full-screen ones while the first video or a search loads, another each time
- **Semantic Search** - Describe what you are looking for, and limit it to a range of years
- **Similar Videos** - Find more like the video you are watching
- **Presets** - Decide which collections and videos the home feed plays
- **Favorites** - Keep videos, and swipe through them later
- **iCloud Sync** - The same presets and favorites on your iPhone and iPad. It is off until you turn it on in Settings, and you choose whether to merge or replace what is on both. Copies from before a change can be put back
- **Trim & Save** - Cut out a part and save it to Photos
- **Double Speed** - Hold a finger on the video
- **Start Position** - Longer videos start at a random point, or at the beginning if you prefer

## 🧠 Powered By

- **[Internet Archive](https://archive.org)** - All videos and their details
- **OpenAI** - Embeddings for the semantic search
- **Pinecone** - Vector database for search and similar videos
- **AVFoundation** - Playback and trimming
- **iCloud** - Carries presets and favorites between your devices, if you turn sync on
- **SQLite** - The collections and video identifiers that come with the app
- **Mixpanel** - Anonymous usage statistics

## 📱 Requirements

- iPhone or iPad with iOS 26.0 or later
- Xcode to build it (the current version is built with Xcode 27)
- API keys for OpenAI and Pinecone, only for search and similar videos (see [Setup](#-setup))

## 🔧 Setup

The home feed, favorites and trimming work without any keys. iCloud sync needs an App ID with the iCloud capability, and never syncs without it. [docs/icloud_sync.md](docs/icloud_sync.md) shows how to try it with a folder instead.

For search and similar videos:

1. In Xcode, duplicate the "LostArchiveTV" scheme (Product > Scheme > Manage Schemes)
2. Name it "LostArchiveTV-Dev", and turn "Shared" off so that it is never committed
3. Add these environment variables to its Run action:
   - `OPENAI_API_KEY`
   - `PINECONE_API_KEY`
   - `PINECONE_HOST`

Never put real values into `SecretsTemplate.swift`. [docs/secure_api_keys.md](docs/secure_api_keys.md) explains how release builds get them.

## 🧪 Building and Testing

```bash
xcodebuild -scheme LostArchiveTV -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath .build build
xcodebuild -scheme LostArchiveTV -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath .build test
```

`xcrun simctl list devices available` shows the simulators you have. The tests use Swift Testing. `scripts/synccore-check.sh` runs those of the sync core on the Mac in seconds.

`scripts/swipetest.py` swipes through the app in a simulator and measures how quickly videos appear. Run it with `--help` for its options.

## 🛠️ How It Works

Each feed has one `PlaybackQueue`, which decides what plays next, loads it in advance, and deals with slow servers and lost connections. [docs/preloading_and_cacheing.md](docs/preloading_and_cacheing.md) describes it.

With iCloud sync, the lists on the device stay the original. Something is only ever removed because the user has deleted it on some device, never because it is missing in iCloud. [docs/icloud_sync.md](docs/icloud_sync.md) has the rules.

[CLAUDE.md](CLAUDE.md) has an overview of the code and of the other documents.

## 📄 License

MIT
