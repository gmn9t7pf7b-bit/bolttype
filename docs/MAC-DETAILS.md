# BoltType (früher Murmel) – Diktieren mit kleiner Kugel

Native macOS-App (Swift, Intel + Apple Silicon, ab macOS 14) zum Diktieren per Cloud-Erkennung mit eigenem API-Key.
Eigene Alternative zu Spokenly, gebaut am 2026-12-10.

## Bedienung
- **Halten:** rechte ⌘-Taste gedrückt halten → sprechen → loslassen → Text wird eingefügt. (Einstellbar: rechte ⌥/⌃/⇧, fn.)
  Kurzes Antippen oder Kürzel wie ⌘C lösen nichts aus.
- **Umschalten:** `⌃⌥D` einmal = Start, nochmal = Stopp (frei belegbar). Klick auf die Kugel macht dasselbe.
- **Return** beendet eine per Kürzel gestartete Aufnahme und fügt ein (Return wird dabei abgefangen). **Esc** bricht ab.
- **Anzeige:** kleiner runder Knopf aus dunklem Glas, frei verschiebbar (ziehen), Scrollen = Größe, Rechtsklick = Menü.
  Ruhe: Mikrofon · Sprechen: weiße Wellenbalken + schillernder Ring/Halo nach Lautstärke · Erkennen: drei Punkte ·
  grünes Häkchen = eingefügt · Pille „Kopiert ⌘V“ = Zwischenablage · Pille mit ⚠︎ = Fehler.
- **Menüleiste:** Klick öffnet ein kleines Fenster (Status, Kürzel, letzter Text, Modell), Rechtsklick ein Menü.
- **Design (seit 2026-12-10 abends):** Apple-Stil – dunkles Milchglas wie Dynamic Island/Siri, ein schillernder Akzent
  (wie Apple Intelligence), Einstellungen mit Seitenleiste wie die Systemeinstellungen. Vorbilder: Spokenly (Pille unten), Blitztext (Menüleisten-Karten).
- **Einfügen:** Steht der Cursor in einem Textfeld, wird eingefügt (alte Zwischenablage wird danach wiederhergestellt).
  Sonst bleibt der Text in der Zwischenablage (⌘V).

## Rückfragen von Claude (MCP)
BoltType bringt einen MCP-Server mit (`ask_user_dictation`, gleiche Schnittstelle wie bei Spokenly: `questions: [String]`).
Eingetragen in Claude Code (User-Scope):
```
claude mcp add --scope user bolttype -- /Applications/BoltType.app/Contents/MacOS/bolttype-mcp
```
Frage erscheint als Karte neben der Kugel, Aufnahme startet sofort. Enter = fertig, Esc = überspringen, oder tippen.
Werkzeugname in Claude Code: `mcp__bolttype__ask_user_dictation`.

## Erkennung (seit 2026-12-11: Anbieter + Live)
Einstellungen → Erkennung: **Art** (Live oder Normal) → **Anbieter** → **API-Key** → **Modell** (freies Feld + Vorschläge).
- **Live (Standard):** Ton wird schon beim Sprechen per WebSocket übertragen, Text ist direkt nach dem Loslassen da.
  ElevenLabs `scribe_v3_live` (Standard), OpenAI `gpt-live-transcribe`, Gemini `gemini-transcribe-live-1`.
  Bei Rückfragen von Claude erscheint der erkannte Text live in der Frage-Karte.
  Klappt die Live-Verbindung nicht, wird die Aufnahme automatisch als Datei geschickt (Datei-Modell des Anbieters).
- **Normal:** Upload nach dem Sprechen. ElevenLabs `scribe_v3`, OpenAI `gpt-transcribe`/`gpt-4o-mini-transcribe`/`whisper-1`,
  Gemini (`gemini-3.5-flash-lite` schreibt die Aufnahme ab), Groq `whisper-large-v3-turbo`, eigener OpenAI-kompatibler Endpunkt.
- Keys je Anbieter im Schlüsselbund (`apikey.<anbieter>`), Erkennung und Nachbearbeitung teilen sich den Key desselben Anbieters.

## Nachbearbeitung
Einstellungen → Nachbearbeitung: Textmodell bereinigt das Diktat (Satzzeichen, Füllwörter, Selbstkorrekturen, Namen) –
wie bei Spokenly. Standard: OpenAI `gpt-6-luna` (Reasoning aus). Auch Gemini (`gemini-3.5-flash-lite`, über den
OpenAI-kompatiblen Endpunkt), Groq oder eigener Endpunkt. Anweisung frei editierbar, „Eigene Wörter“ werden mitgegeben.
Schlägt die Nachbearbeitung fehl, wird der unbearbeitete Text eingefügt und kurz ein Hinweis gezeigt.

## Bauen / Installieren
```
./scripts/build.sh install
```
Signiert mit dem Apple-Development-Zertifikat → Mikrofon/Bedienungshilfen-Freigabe bleibt über Neubauten erhalten.

## Sicherheit (geprüft 2026-12-10, security-audit Guidance-Modus)
- API-Keys nur im macOS-Schlüsselbund (`WhenUnlockedThisDeviceOnly`), nie in Dateien/Logs.
- MCP-HTTP-Server nur auf `127.0.0.1:51190`, Bearer-Token (32 Byte Zufall, Datei `~/Library/Application Support/BoltType/mcp.json`, 0600, Ordner 0700),
  Vergleich in konstanter Zeit, Host-Header-Prüfung (gegen DNS-Rebinding), Anfragen mit `Origin` (Browser) werden abgewiesen, Body ≤ 1 MB, max. 10 Fragen à 4000 Zeichen.
- Erkennungs-Endpunkt nur per https/wss (http nur für localhost); Modellnamen werden geprüft (landen in URLs).
- Live: ephemere URLSession, Puffer begrenzt (2 Min. beim Verbindungsaufbau, Nachrichten ≤ 4 MB), Abbruch-Timeout 15 s.
  Gemini-Live verlangt den Key als URL-Parameter – die URL wird nie geloggt oder angezeigt, Fehlertexte sind generisch.
- Fehlermeldungen der Anbieter werden gefiltert (OpenAI schickt z. B. den eingegebenen Key im Fehlertext zurück).
- Nachbearbeitung: Diktat in `<diktat>`-Tags, Anweisung „nicht beantworten“, Antworten > 2× Länge werden verworfen.
- Diktat-Verlauf nur im Arbeitsspeicher; keine Audiodateien auf der Platte.
- Tasten-Überwachung wertet nur die Halte-Taste/Esc aus, protokolliert nichts.
