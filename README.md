# BoltType – Diktieren mit kleiner Kugel

Sprechen statt tippen – auf **macOS** und **Windows**. Eine kleine, verschiebbare Kugel zeigt, dass zugehört wird;
der erkannte Text landet direkt dort, wo der Cursor steht. Erkennung über Anbieter deiner Wahl
(ElevenLabs, OpenAI, Google Gemini, Groq oder ein eigener OpenAI-kompatibler Endpunkt) mit **deinem eigenen API-Key**.

*English summary below.*

## Funktionen
- **Halten zum Sprechen** (Mac: rechte ⌘ · Windows: rechte Strg) – loslassen fügt ein.
- **Starten/Stoppen per Kürzel** (Mac: ⌃⌥D · Windows: Strg+Alt+D, frei belegbar). Während so einer Aufnahme fügt auch **Return/Enter** ein. **Esc** bricht ab.
- **Live-Erkennung**: Text ist direkt nach dem Sprechen da (ElevenLabs Scribe Live, OpenAI Realtime, Gemini Live) – mit automatischem Rückfall auf Datei-Upload.
- **Modi mit eigenem Kürzel**: Wortgenau, Aufräumen, Ruhig, Emoji – und eigene (z. B. „Ins Spanische übersetzen“). Jeder Modus hat einen eigenen Auftrag ans Textmodell.
- **Wörterbuch**: Fachbegriffe, Ersetzungen („n acht n“ → „n8n“), Uhrzeiten als Ziffern („sechzehn Uhr dreißig“ → „16:30 Uhr“), Schweizer Schreibweise (ss statt ß).
- **Verlauf** verschlüsselt auf der Festplatte, Speicherdauer wählbar (Standard 1 Tag; 48 h, 7/30/90 Tage, immer). Fehlgeschlagene Aufnahmen bleiben drin: anhören, erneut versuchen – und BoltType versucht es im Hintergrund selbst.
- **Meetings**: im Raum oder online (Mikrofon + Ton vom Computer), Transkript nach Personen (mit ElevenLabs), Namen änderbar, Zusammenfassung mit Entscheidungen und To-dos, Live-Notizen (Beta), Export als Markdown/Untertitel.
- **Audiodateien** (Sprachmemos, Sprachnachrichten) in Text umwandeln oder als Meeting auswerten.
- **Erkennung auf dem Gerät**: offline und kostenlos – Mac mit Apples Spracherkennung (ab macOS 26 SpeechAnalyzer), Windows mit NVIDIA Parakeet v3 (einmaliger Download ≈ 490 MB, per Prüfsumme kontrolliert). Mit Gerätecheck und Geschwindigkeitstest.
- **Updates in der App** (aus den Veröffentlichungen dieses Projekts, mit Prüfsumme).
- **Rückfragen für KI-Assistenten** (MCP-Werkzeug `ask_user_dictation`; Claude Code, Codex, Gemini CLI, OpenCode, alle MCP-Programme): die KI fragt – auf Wunsch laut vorgelesen –, du antwortest per Sprache.

## Installieren

### macOS (ab macOS 14, Apple Silicon + Intel)
**Fertiges Paket:** `BoltType-<Version>-macOS.dmg` öffnen, BoltType auf „Programme“ ziehen.
BoltType ist (noch) nicht bei Apple notarisiert – beim ersten Öffnen einmalig erlauben:
Systemeinstellungen → Datenschutz & Sicherheit → „Trotzdem öffnen“.

**Aus dem Quellcode** (braucht nur die Xcode Command Line Tools, kein Apple-Konto):
```bash
./scripts/install-mac.sh          # bauen + installieren
./scripts/install-mac.sh --mcp    # zusätzlich in Claude Code eintragen
```

### Windows (10 ab 1809, 11)
`BoltType-<Version>-Windows-Setup.exe` ausführen – installiert pro Benutzer, **ohne Administratorrechte**,
optional mit Autostart und Eintrag in Claude Code. Deinstallation über „Apps“; dabei kannst du auch Keys und Einstellungen löschen.
Windows SmartScreen warnt bei noch unbekannten Programmen: „Weitere Informationen“ → „Trotzdem ausführen“.

**Aus dem Quellcode:** .NET 8 SDK + [Inno Setup 6](https://jrsoftware.org/isinfo.php), dann `pwsh windows/scripts/build.ps1`.

## Einrichten
1. BoltType starten – die Einstellungen öffnen sich beim ersten Mal auf „Erkennung“.
2. Anbieter wählen und API-Key einfügen (Feld, ⌘V/Strg+V oder Knopf „Einfügen“) → Speichern → Testen.
3. Mac: Mikrofon + Bedienungshilfen erlauben. Windows: Einstellungen → Datenschutz → Mikrofon → „Desktop-Apps Zugriff erlauben“.

| Anbieter | Live | Datei | Nachbearbeitung | Key von |
|---|---|---|---|---|
| ElevenLabs | ✓ | ✓ | – | elevenlabs.io → Developers → API Keys |
| OpenAI | ✓ | ✓ | ✓ | platform.openai.com → API keys |
| Google Gemini | ✓ | ✓ | ✓ | aistudio.google.com → Get API key |
| Groq | – | ✓ | ✓ | console.groq.com → API Keys |
| Eigener Endpunkt | – | ✓ | ✓ | OpenAI-kompatibel, nur https (oder localhost) |

Die Kosten rechnet der Anbieter direkt mit dir ab.

## Claude Code (optional)
Einstellungen → Claude → Befehl kopieren und im Terminal ausführen, z. B. am Mac:
```bash
claude mcp add --scope user bolttype -- /Applications/BoltType.app/Contents/MacOS/bolttype-mcp
```
Danach kann Claude mit `mcp__bolttype__ask_user_dictation` Fragen stellen; die Frage erscheint als Karte neben der Kugel.

## Datenschutz & Sicherheit
- **Keine Telemetrie, kein eigener Server.** Audio geht nur an den gewählten Anbieter.
- **API-Keys** nur im macOS-Schlüsselbund bzw. in der Windows-Anmeldeinformationsverwaltung – nie in Dateien oder Logs.
- **Verlauf, Meetings und Aufnahmen nur verschlüsselt** (Mac: AES-GCM, Schlüssel im Schlüsselbund, nur dieses Gerät · Windows: DPAPI, nur dein Windows-Konto) und nur so lange wie eingestellt. Meeting-Aufnahmen werden nach dem fertigen Transkript gelöscht.
- **Updates** nur von GitHub, mit SHA-256-Prüfung und Prüfung der App-Signatur (Bundle-ID; ab Developer-ID-Signatur auch Team).
- Eingefügter Text wird als „vorübergehend“ markiert (Zwischenablage-Verlauf/-Manager ignorieren ihn), die alte Zwischenablage wird wiederhergestellt.
- **MCP-Server** nur auf `127.0.0.1`, mit zufälligem Token (Datei nur für deinen Benutzer lesbar), Host-/Origin-Prüfung gegen Browser-Angriffe, Größenlimits.
- Endpunkte nur per https/wss; Fehlermeldungen der Anbieter werden gefiltert (manche schicken den Key zurück).
- Die Tastatur-Überwachung wertet nur Halte-Taste, Esc und (während einer Kürzel-Aufnahme) Return aus und speichert nichts.

Sicherheitslücke gefunden? Siehe [SECURITY.md](SECURITY.md).

## Projektaufbau
- `Sources/` – macOS-App (Swift, AppKit + SwiftUI) und `bolttype-mcp` (stdio⇄HTTP-Brücke für Claude Code). Details: [docs/MAC-DETAILS.md](docs/MAC-DETAILS.md)
- `windows/` – Windows-App (C#/.NET 8, WPF): `BoltType.Core` (plattformneutral: Erkennung, Live, Nachbearbeitung, MCP – mit Tests),
  `BoltType` (Oberfläche, Tastatur, Mikrofon, Einfügen), `bolttype-mcp` (Brücke, nativ kompiliert), `installer/` (Inno Setup).
- `.github/workflows/build.yml` – baut und testet beide Versionen, inkl. Ende-zu-Ende-Selbsttest unter Windows.

## Lizenz
Kostenlos nutzbar, Veränderungen und Weiterentwicklungen nur mit ausdrücklicher schriftlicher Erlaubnis – siehe [LICENSE](LICENSE).
Der Quellcode ist einsehbar, aber **nicht Open Source** im Sinne der OSI.

---

## English
BoltType is a small dictation app for macOS and Windows: hold a key (right ⌘ / right Ctrl), speak, release – the text is typed
where your cursor is. Bring your own API key (ElevenLabs, OpenAI, Gemini, Groq or any OpenAI-compatible endpoint), live
streaming recognition, optional AI clean-up, and an MCP tool (`ask_user_dictation`) so Claude Code can ask you questions by voice.
Keys stay in the OS credential store, no telemetry, no audio on disk. The UI is currently German.
