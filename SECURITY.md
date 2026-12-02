# Security

## Supported versions

Only the latest release of Almanac gets security fixes. Almanac checks for updates once a day, and
**Check for Updates…** in the app menu gets the newest one right away.

## Reporting a vulnerability

Please report it privately, not in a public issue:

- **GitHub:** [report a vulnerability](https://github.com/MaxMusing/almanac/security/advisories/new)
  (private vulnerability reporting).
- **Email**, if you can't use GitHub: max@maxmusing.com.

Say what you found, the Almanac version, and how to reproduce it if you can.

## What to expect

- A reply within a few days to say it arrived.
- A fix, shipped as an update, and a published advisory once people can install it.
- Credit in the advisory and release notes, if you'd like it, under the name you choose.

## Scope

In scope: the Almanac app, and how it's built, released and updated (this repository, its GitHub
Actions workflows, the release DMG, the Sparkle appcast and updates).

Out of scope: what Almanac downloads, as published by others: Wikipedia and other Kiwix collections,
models on Hugging Face, and OpenStreetMap data. Report problems in those to their publishers. A bug
in how Almanac reads or checks them is in scope.

## How Almanac protects you

- **Downloads are checked.** Everything is downloaded over HTTPS. Models, map packs and map fonts
  are pinned to a SHA-256 in [`catalog/catalog.json`](catalog/catalog.json), and Library files are
  checked against the SHA-256 Kiwix publishes for them. A file that doesn't match is deleted, never
  used.
- **Updates are signed.** Each update is signed with an EdDSA key, and the installed app checks the
  signature against the public key built into it before installing anything.
- **Library pages stay offline.** Articles and maps can't load anything from the network, even if a
  page tries to.
- **Nothing about you leaves your Mac.** No accounts, no analytics. Almanac goes online only for the
  downloads you choose and to check for updates.
