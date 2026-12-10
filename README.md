# Murmel – Diktieren mit kleiner Kugel

Native macOS-App (Swift, Intel + Apple Silicon, ab macOS 14) zum Diktieren per Cloud-Erkennung mit eigenem API-Key.
Eigene Alternative zu Spokenly, gebaut am 2026-12-10.

## Bedienung
- **Halten:** rechte ⌘-Taste gedrückt halten → sprechen → loslassen → Text wird eingefügt. (Einstellbar: rechte ⌥/⌃/⇧, fn.)
  Kurzes Antippen oder Kürzel wie ⌘C lösen nichts aus.
- **Umschalten:** `⌃⌥D` einmal = Start, nochmal = Stopp (frei belegbar). Klick auf die Kugel macht dasselbe.
- **Esc** bricht eine Aufnahme ab.
- **Anzeige:** kleiner runder Knopf aus dunklem Glas, frei verschiebbar (ziehen), Scrollen = Größe, Rechtsklick = Menü.
  Ruhe: Mikrofon · Sprechen: weiße Wellenbalken + schillernder Ring/Halo nach Lautstärke · Erkennen: drei Punkte ·
  grünes Häkchen = eingefügt · Pille „Kopiert ⌘V“ = Zwischenablage · Pille mit ⚠︎ = Fehler.
- **Menüleiste:** Klick öffnet ein kleines Fenster (Status, Kürzel, letzter Text, Modell), Rechtsklick ein Menü.
- **Design (seit 2026-12-10 abends):** Apple-Stil – dunkles Milchglas wie Dynamic Island/Siri, ein schillernder Akzent
  (wie Apple Intelligence), Einstellungen mit Seitenleiste wie die Systemeinstellungen. Vorbilder: Spokenly (Pille unten), Blitztext (Menüleisten-Karten).
- **Einfügen:** Steht der Cursor in einem Textfeld, wird eingefügt (alte Zwischenablage wird danach wiederhergestellt).
  Sonst bleibt der Text in der Zwischenablage (⌘V).

## Rückfragen von Claude (MCP)
Murmel bringt einen MCP-Server mit (`ask_user_dictation`, gleiche Schnittstelle wie bei Spokenly: `questions: [String]`).
Eingetragen in Claude Code (User-Scope):
```
claude mcp add --scope user murmel -- /Applications/Murmel.app/Contents/MacOS/murmel-mcp
```
Frage erscheint als Karte neben der Kugel, Aufnahme startet sofort. Enter = fertig, Esc = überspringen, oder tippen.
Werkzeugname in Claude Code: `mcp__murmel__ask_user_dictation`.

## Erkennung & Kosten
OpenAI `gpt-4o-mini-transcribe` (≈0,3 ct/Min, Standard), `gpt-4o-transcribe`/`whisper-1` (≈0,6 ct/Min),
Groq `whisper-large-v3-turbo` (≈0,07 ct/Min) oder eigener OpenAI-kompatibler Endpunkt.
Aufnahme als 16 kHz Mono-WAV; leise Aufnahmen werden nicht hochgeladen. Keine Abo-Kosten.

## Bauen / Installieren
```
./scripts/build.sh install
```
Signiert mit dem Apple-Development-Zertifikat → Mikrofon/Bedienungshilfen-Freigabe bleibt über Neubauten erhalten.

## Sicherheit (geprüft 2026-12-10, security-audit Guidance-Modus)
- API-Keys nur im macOS-Schlüsselbund (`WhenUnlockedThisDeviceOnly`), nie in Dateien/Logs.
- MCP-HTTP-Server nur auf `127.0.0.1:51190`, Bearer-Token (32 Byte Zufall, Datei `~/Library/Application Support/Murmel/mcp.json`, 0600, Ordner 0700),
  Vergleich in konstanter Zeit, Host-Header-Prüfung (gegen DNS-Rebinding), Anfragen mit `Origin` (Browser) werden abgewiesen, Body ≤ 1 MB, max. 10 Fragen à 4000 Zeichen.
- Erkennungs-Endpunkt nur per https (http nur für localhost).
- Diktat-Verlauf nur im Arbeitsspeicher; keine Audiodateien auf der Platte.
- Tasten-Überwachung wertet nur die Halte-Taste/Esc aus, protokolliert nichts.
