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
