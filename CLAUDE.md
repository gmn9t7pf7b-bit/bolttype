# Riffex (früher Murmel) – Entwickler-Notizen

- Swift Package, zwei Targets: `Murmel` (App, AppKit+SwiftUI, LSUIElement) und `murmel-mcp` (stdio⇄HTTP-Brücke für Claude Code).
- Seit 2026-12-11 heißt die App **Riffex** (`/Applications/Riffex.app`, MCP `riffex` → `mcp__riffex__ask_user_dictation`, Binary `riffex-mcp`).
  Intern bewusst weiter „murmel“: Bundle-ID `com.jojuworld.murmel` (Mikrofon/Bedienungshilfen-Freigabe, Schlüsselbund, UserDefaults),
  Ordner `~/Library/Application Support/Murmel` (MCP-Token), Swift-Targets/Ordner `Murmel` + `murmel-mcp`, Build: `./scripts/build.sh install`.
- Dateien: `DictationController` (Zustandsmaschine, Fragen-Warteschlange), `Orb.swift` (Kugel-Fenster + Canvas-Animation),
  `QuestionPanel.swift` (Frage-Karte, nicht-aktivierendes Panel), `MCPServer.swift` (JSON-RPC über HTTP auf 127.0.0.1),
  `LiveTranscriber` (WebSocket-Live-Erkennung, drei Dialekte: ElevenLabs/OpenAI/Gemini), `PostProcessor` (Chat-Completions-Nachbearbeitung),
  `HotkeyManager` (Halte-Taste via NSEvent-Monitor, Umschalt-Kürzel via Carbon RegisterEventHotKey), `TextInserter` (AX-Fokusprüfung + ⌘V).
- UI-Screenshots ohne Bildschirmfreigabe: `swift build && MURMEL_SNAPSHOT=/pfad .build/debug/Murmel` (nur Debug-Build).
- Claude-Buddy-Hook (`~/.claude/settings.json`) matcht bisher nur `mcp__spokenly__ask_user_dictation` – für Murmel ggf. `mcp__riffex__ask_user_dictation` ergänzen.
- Design-Tokens + gemeinsame Bausteine in `Design.swift` (`Brand.name` = Produktname an EINER Stelle, `Glass`, `WaveformBars`, `KeyCap`, `AppMark`).
- Swift-Sprachmodus 5 (tools-version 5.9), damit Concurrency-Checks nicht blockieren.

## Stand
- 2026-12-10: v1.0 gebaut, installiert, MCP in Claude Code eingetragen (Connected). Getestet: Build, MCP-Handshake, tools/list,
  Abbruch per notifications/cancelled, Token/Host/Origin-Abwehr, UI-Renderings. Offen: API-Key eintragen, Mikrofon + Bedienungshilfen
  erlauben, echter Sprachtest durch Jonas.
- 2026-12-10 abends: Redesign im Apple-Stil (Jonas fand v1 „altbacken“). Name „Murmel“ gefällt Jonas nicht – neuer Name offen (Umbenennen: `Brand.name`, Bundle-Name/Info.plist, build.sh, MCP-Eintrag).
- 2026-12-11: Anbieter-Auswahl (ElevenLabs/OpenAI/Gemini/Groq/eigener), Live-Erkennung (Standard ElevenLabs `scribe_v3_live`)
  mit Datei-Rückfall, Nachbearbeitung (Standard OpenAI `gpt-6-luna`). Neue UserDefaults-Keys `sttMode/sttProvider/sttModel/post*`
  (alte `provider/model` werden ignoriert). Geprüft: Build, UI-Renderings, WebSocket-Handshake aller drei Live-Endpunkte (HTTP 101).
  NICHT geprüft: echtes Diktat (keine Keys hinterlegt) – Protokolle nach Doku (ElevenLabs AsyncAPI, OpenAI Realtime-Guide, Gemini Live-Doku).
  Offen: Keys (ElevenLabs + OpenAI) eintragen, Sprachtest; Keyterms für ElevenLabs-Live fehlen (Array-Kodierung undokumentiert).
  Neuer Name gesucht – Pokémon-Vorschläge gemacht (Favorit Plaudagei).
- 2026-12-11: umbenannt in **Riffex** (Jonas' Wahl aus Pokémon-Vorschlägen). Alte Murmel.app entfernt, MCP-Eintrag `murmel` → `riffex` umgestellt und getestet (Connected, tools/list).
- 2026-12-11: ElevenLabs-Key (…3b62) per `npx @elevenlabs/cli onboard init` (OAuth) erzeugt, Testanfrage ok, in den Schlüsselbund
  (`com.jojuworld.murmel` / `apikey.elevenlabs`, ThisDeviceOnly) verschoben; `.env` gelöscht (lag im Google-Drive-Ordner). `/.env` steht in .gitignore.
  Offen: OpenAI-Key, echter Sprachtest.
