# Vamjoke News

Offline-first news gathering with a private local AI, inspired by [Horizon](https://github.com/Thysrael/Horizon).
Android + Windows desktop, built with Flutter.

## What it does

- **Collects news on your schedule** — every 1, 3, 4, 6 or 7 days, from Google News search topics and any RSS/Atom feeds you add.
- **Shows the source on every story** — each item carries its publisher (feed name, RSS `<source>` tag, or the publisher's domain) as a labelled chip in the feed, on cards, and in the story view.
- **Topics you choose** — with suggested topics (local AI, gaming, free APIs, LLMs, and more) you can toggle on in one tap.
- **Smart cache** — feeds are cached for 8 hours, kept in SQLite with a size bound and conditional requests, so refreshes are cheap on data and battery.
- **Local GGUF models** — Qwen, Gemma, Llama, Phi, Mistral and friends run on-device through llama.cpp (`llama_cpp_dart`). Any GGUF the bundled runtime understands is accepted, including the newest families (`qwen35`, `qwen4`, `gemma4`) and split/sharded models. CPU-only, small context by default, unloads when idle to keep the phone cool.
- **Online OpenAI-compatible API** — OpenAI, Groq, OpenRouter, Together, or a local Ollama endpoint, with presets and streaming.
- **Offline chat** — a private conversation with your model, with the same provider switch.
- **Night chess** — a small chess board where the model can pick its moves (with a built-in minimax fallback), so the game works even without a model.
- **Auto-expiry** — stories disappear after 1–7 days (your choice); bookmarks are kept.
- **X-style dark theme** with a light theme that follows the system.

## Build

```bash
flutter pub get
flutter run                # Android device or Windows desktop
flutter test               # 12 unit + widget tests
flutter build apk --release
flutter build windows --release
```

For Windows, the llama.cpp runtime DLL (`windows/runtime/llama.dll`) is copied next to the executable.

## Releases

Signed release builds are attached to [GitHub Releases](https://github.com/hernlord-web/Vamjoke-news/releases):
an Android APK and a Windows zip/exe.

### 1.6.0

- **Newsroom hub.** A new all-in-one hub reachable from the home page and
  settings: daily briefings (AI or link-only), saved stories, feed health and
  source management, storage usage with pruning/backup, diagnostics, and web
  search settings.
- **Local-first core split.** Database, safe HTTP, notification, secret-store
  and background-sync services now live under `lib/core/`, with AI, news,
  RAG, search and chess logic under `lib/services/`.
- **Chess engine upgrade.** The new pawn engine plays legal moves at
  temperature 0 and samples only legal moves with a seeded temperature.
- **Phone header fixes.** Long titles ellipsize on one line, and the
  connection badge plus header buttons no longer overflow at 390 px.

### 1.5.1

- **Android database actually loads.** In 1.5.0 the SQLite library was still
  shipped as a Flutter asset and copied into the app's writable folder, which
  Android 10+ refuses to load — so the app still had no database, feeds, or
  settings. `libsqlite3.so` is now bundled into the APK's native library
  folder (`lib/arm64-v8a/`) by a build hook (`hook/build.dart`), alongside
  `libllama.so`, and opened by name. This fixes startup, news sync, chat and
  chess on Android.

### 1.5.0

- **Android crash fixed.** The app no longer fails at launch with
  "Failed to load dynamic library libsqlite3.so": SQLite 3.50.4 is compiled
  from the official source (arm64 `libsqlite3.so` + Windows `sqlite3.dll`)
  and shipped as an app asset, loaded before the database opens. Feeds,
  topics (including Gaming) and saved settings now load on a fresh install.
- **GGUF is always first.** An uploaded local model now takes priority for
  chat, the AI horizon brief and chess, even if an online API is also
  configured. The online API is only used as a fallback when no GGUF is
  installed.
- **Verified feeds.** Live feed sync was simulated end to end: Gaming,
  Free API and Local AI each returned ~35 stories and the Gaming tab showed
  them.

### 1.4.2

- **News refreshes again.** "Sync now" (and the empty-state Sync button) always
  fetches fresh feeds instead of silently serving the 8-hour cache, and shows
  the result in a snackbar. A sync stuck on a flaky network can no longer lock
  the button for the rest of the session.
- **Chat with your loaded model.** The chat sends just your question (no
  growing transcript), and local generation tries the model's chat template,
  then the built-in family templates, then a bare prompt — so small GGUFs
  such as Qwen no longer return empty replies. The chat also picks the first
  usable local model automatically if none is selected yet.
- **AI Horizon brief.** The home screen has a new "AI horizon brief" card:
  the configured model (local GGUF or online API) writes a short briefing
  across today's top stories; it is saved across restarts.
- **Chess plays with the model.** When an AI model is configured, it picks
  the black reply from the legal move list; the built-in engine steps in only
  if the model is unset, fails, or suggests an illegal move. The status badge
  shows MODEL or ENGINE accordingly.

### 1.4.1

Android release builds now use the CPU-only llama.cpp runtime. The previous
1.4.0 APK was built against a Hexagon/OpenCL AAR that hard-linked GPU/DSP
backends; on phones without matching drivers the runtime failed to load and
valid GGUF models showed "The GGUF file could not be opened". CPU-only loading
works on every arm64 Android device.

### 1.4.0

Local GGUF models now import reliably and are actually used:

- Importing a GGUF no longer fails with "The GGUF file could not be opened" —
  the private `models/` folder is created before the copy, and the file
  picker's cache copy (which used to pile up in Android's cache) is deleted
  after the import.
- Multi-select imports every picked file; split GGUF shards are imported
  together and the first shard is selected so llama.cpp finds the others.
- An imported model is loaded immediately after import (it was previously
  listed but never loaded), and the app now shows when it is ready for chat.
- Loading is more robust: the KV cache type is chosen from the model's head
  dimensions, and a model that still fails to create a context is retried
  once with a conservative CPU/f16-KV configuration.
- Unloading releases the model and the next question reloads it.

## Privacy

News is fetched directly from public RSS endpoints. Chat prompts and summaries go only to the model you configure — on-device GGUF by default, or the online provider you pick. No account, no telemetry.

## License

MIT
