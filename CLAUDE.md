# BoltType (früher Riffex, davor Murmel) – Entwickler-Notizen

- Swift Package, zwei Targets: `Murmel` (App, AppKit+SwiftUI, LSUIElement) und `murmel-mcp` (stdio⇄HTTP-Brücke für Claude Code).
- Seit 2026-12-13 heißt die App **BoltType** (`/Applications/BoltType.app`, MCP `bolttype` → `mcp__bolttype__ask_user_dictation`, Binary `bolttype-mcp`,
  Repo `gmn9t7pf7b-bit/bolttype`, Windows-Projekte `windows/src/BoltType*`). Vorher Riffex (11.–13.12.), davor Murmel.
  Intern bewusst weiter „murmel“: Bundle-ID `com.jojuworld.murmel` (Mikrofon/Bedienungshilfen-Freigabe, Schlüsselbund, UserDefaults),
  Ordner `~/Library/Application Support/Murmel` (MCP-Token), Swift-Targets/Ordner `Murmel` + `murmel-mcp`, Build: `./scripts/build.sh install`.
- Dateien: `DictationController` (Zustandsmaschine, Fragen-Warteschlange), `Orb.swift` (Kugel-Fenster + Canvas-Animation),
  `QuestionPanel.swift` (Frage-Karte, nicht-aktivierendes Panel), `MCPServer.swift` (JSON-RPC über HTTP auf 127.0.0.1),
  `LiveTranscriber` (WebSocket-Live-Erkennung, drei Dialekte: ElevenLabs/OpenAI/Gemini), `PostProcessor` (Chat-Completions-Nachbearbeitung),
  `HotkeyManager` (Halte-Taste via NSEvent-Monitor, Umschalt-Kürzel via Carbon RegisterEventHotKey), `TextInserter` (AX-Fokusprüfung + ⌘V).
- UI-Screenshots ohne Bildschirmfreigabe: `swift build && MURMEL_SNAPSHOT=/pfad .build/debug/Murmel` (nur Debug-Build).
- Claude-Buddy-Hook (`~/.claude/settings.json`) matcht bisher nur `mcp__spokenly__ask_user_dictation` – für BoltType ggf. `mcp__bolttype__ask_user_dictation` ergänzen.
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
- 2026-12-11 (Weitergabe/Windows): Ziel = an Dritte weitergeben, später GitHub (noch NICHT öffentlich).
  Entscheidungen (Jonas): Windows als eigene C#/WPF-App, Test über PRIVATES Repo `gmn9t7pf7b-bit/riffex` + GitHub Actions,
  öffentlicher Name ≠ „Riffex“ (Pokémon-Markenrisiko, Vorschläge offen), Mac erst ohne Notarisierung (DMG + Anleitung).
  Mac-Fixes: eigenes Menüleisten-Symbol (Ring + 3 Balken, `AppDelegate.menuBarIcon`), Bearbeiten-Menü → ⌘V/⌘C/⌘A im Key-Feld
  (+ Einfügen-Knopf), Meldungs-Pille wächst am Bildschirmrand zur Mitte (`PillAnchor`, Fenster 700 pt), Frage-Karte bleibt im Bild,
  Return beendet Umschalt-Aufnahme und fügt ein (Carbon-Hotkey id 2/3, nur während Aufnahme registriert).
  Bei Jonas: Umschalt-Kürzel = ⌘L (per `defaults write`; blockiert ⌘L in Browsern). Öffentlicher Standard bleibt ⌃⌥D.
  Weitergabe: `scripts/install-mac.sh` (aus Quellcode, ad-hoc signiert), `scripts/package-mac.sh` → `dist/Riffex-<v>-macOS.dmg`
  (universal, bewusst ad-hoc signiert, damit keine persönliche Zertifikats-E-Mail drinsteht).
  Windows: `windows/` – Riffex.Core (net8.0, testbar auf jedem OS), Riffex (WPF), riffex-mcp (Native AOT), Inno-Installer (pro Benutzer,
  ohne Admin, Deinstallation löscht auf Wunsch Keys/Einstellungen via `Riffex.exe --remove-user-data`), `scripts/build.ps1`, `scripts/smoke-test.ps1`.
  Keys: Windows-Anmeldeinformationsverwaltung (`Riffex:apikey.<anbieter>`), Daten `%APPDATA%\Riffex` (Override `RIFFEX_DATA_DIR`).
  Windows-Halte-Taste rechte Strg, Kürzel Strg+Alt+D, Enter fügt bei Kürzel-Aufnahme ein (LL-Hook schluckt Enter nur dann).
  STAND: Windows-Code geschrieben, aber noch NIE kompiliert/gelaufen – Push ins private Repo scheitert, weil `gh` den Scope `workflow`
  braucht (`gh auth refresh -h github.com -s workflow`, muss Jonas im Browser bestätigen). Danach CI-Lauf prüfen und Fehler beheben.
- 2026-12-11 (später): Jonas hat `gh`-Scope `workflow` freigegeben → Push ins private Repo klappt. CI grün (Mac + Windows: Build, 37 Tests, Installer,
  Smoke-Test App+MCP-Brücke); Artefakte Riffex-Windows/Riffex-macOS. Windows-App auf echtem PC noch nicht von Hand ausprobiert.
  Design-Feedback umgesetzt: beim Sprechen kein farbiger Glow-Ring/Halo mehr (nur graue Kugel + weiße Balken),
  „Eingefügt“ zeigt ein dezentes weißes Häkchen statt grünem (Mac `Orb.swift` + Windows `OrbWindow.cs`). Öffentlicher Name weiter offen.
- 2026-12-11: Fenster-Vordergrund-Fix (Commit 1b4895c): Riffex öffnete sich hinter der Claude-App. Einstellungen jetzt über
  `AppDelegate.bringToFront` (kurz `.floating` + `NSApp.activate()`, dann wieder `.normal`; `activate(ignoringOtherApps:)` wirkt ab macOS 14 nicht
  mehr), Frage-Karte `KeyPanel.level = .statusBar` statt `.floating`; Windows: Einstellungen kurz `Topmost`. Gebaut, NICHT installiert
  (parallele Modi-Session hatte unfertige Änderungen in der Arbeitskopie). Drei Beispiel-Modi für Jonas' Profil („Ins Spanische übersetzen“,
  „Gesprochene Satzzeichen“, „Diktat aufräumen“) an die Modi-Session übergeben.
- 2026-12-11 (Nachtrag): Jonas: bunte Farben (Halo) gut → wieder an, NUR der harte Glow-Ring um die Kugel bleibt weg.
  Enter bei Kürzel-Aufnahme: beendet, fügt ein UND gibt Return an die App weiter (120 ms nach ⌘V; Mac `TextInserter.sendReturnSoon`,
  Windows `SendReturnAsync`). Beenden per Kürzel → kein Return.
  Tempo: Nachbearbeitung (gpt-6-luna) kostet ~0,9–2 s (gemessen per curl, `service_tier: priority` brachte nichts).
  Jetzt: ≤ 5 Wörter ohne Füllwort/Wiederholung → keine Nachbearbeitung (`PostProcessor.canSkip`/`CanSkip`), Verbindung zum Textmodell
  wird beim Aufnahmestart vorgewärmt (GET /models, nur Mac), Zeit-Log in Konsole.app (Subsystem com.jojuworld.murmel, Kategorie timing).
  CI grün (42 Tests).
- 2026-12-11 nachmittags: Jonas' Zeit-Log: Erkennung ~0,2 s, Nachbearbeitung 1,6–2,6 s (= ganzer Lag). Gebaut, aber wegen parallelem
  Umbau der Sitzung „Murmeltool vs. Blitztext“ NICHT selbst committet (an sie übergeben): spekulative Nachbearbeitung schon beim Sprechen
  (bei 0,45 s Pause, DictationController `scheduleSpeculation`/`takeSpeculation`) + Standard-Textmodell gpt-5.4-nano (~1,1 s, gemessen).
- 2026-12-11: Start-/Stopp-Töne: Jonas fand Tink/Pop „billig“ → eigener synthetisierter Glocken-Zweiklang (Start E5→H5 aufsteigend, Stopp absteigend,
  sanfter Einsatz, leichte Schwebung, kurzer Raumhall), im Speicher erzeugt: Mac `Chimes.swift`, Windows `Sounds.cs` (gleiche Synthese). Commit b0a1ae5, installiert.
- 2026-12-11 abends: **Feedback-Knopf** (Fehler / Neue Funktion / Sicherheit). Mac: `Feedback.swift` (eigenes Fenster), erreichbar im
  Menüleisten-Fenster („Feedback“) und Rechtsklick-Menü („Feedback senden …“). Windows: `Riffex.Core/Feedback.cs` (+ `FeedbackTests.cs`),
  `Riffex/FeedbackWindow.cs`, Tray-Menü „Feedback senden …“. Beide schicken direkt an `https://feedback.jojuworld.com/api/feedback`
  (Projekt `claude code/feedback`, D1 in der EU, Drossel, Push an Jonas, Lesen in Xatu → Feedback). Mitgeschickt: Kategorie, Text,
  freiwillige E-Mail, App- und OS-Version – keine Diktate/Keys. Beim öffentlichen Umbenennen: Endpunkt bleibt, App-Id `riffex` im Worker
  (`APPS`) ggf. ergänzen. Mac gebaut (swift build ok), NICHT installiert (parallele Session hat offene Änderungen).

- 2026-12-11 spät (Sitzung „Murmeltool vs. Blitztext“): Blitztext/Spokenly-Gleichstand Mac. Neu: `Modes.swift` (Modi mit eigenem Kürzel,
  Carbon-Hotkey-IDs 100+i; Wörterbuch-Regeln `TextRules`), `History.swift` (`Vault` = AES-GCM-Dateien unter Application Support/Murmel/<Ordner>,
  Schlüssel `history.key`; Verlauf mit Speicherdauer, Neuversuch 15 s…1 h), `Support.swift` (Stummschalten, Audiodateien, `Speaker` fürs Vorlesen),
  `Meeting.swift` (Meetings: im Raum/online via ScreenCaptureKit, ElevenLabs-Diarisierung, Mikro = „Ich“, Echo-Filter, Zusammenfassung,
  Live-Notizen Beta, Export md/srt, verschlüsselt, folgen der Verlauf-Speicherdauer), `Updater.swift` (GitHub-Releases `Brand.updateRepo`,
  Asset `*-macOS.dmg`, SHA-256 aus Asset-`digest` Pflicht, Bundle-ID-Check, Team-ID-Pin sobald Developer-ID-signiert; Update-Check klappt erst,
  wenn das Repo öffentlich ist), `LocalRecognizer.swift` (Anbieter „Auf dem Gerät“: macOS 26 SpeechAnalyzer, sonst SFSpeechRecognizer
  on-device; Gerätecheck + Geschwindigkeitstest per TTS-Testsatz). Rechte-⌘+L-Fix: Halte-Aufnahme wird beim Kürzel zur Umschalt-Aufnahme.
  Jonas' 3 eigene Modi gesetzt (Prompts in `.local/jonas-modi.md`, gitignored). Lizenz: Nutzung frei, Änderung nur mit schriftlicher Erlaubnis.
  Installiert. NICHT von Hand getestet: echte Meetings (Systemaudio-Freigabe nötig), Modi-Kürzel, rechte ⌘+L, Vorlesen, Offline-Erkennung.
  Snapshots mit dem Debug-Build lösen jetzt eine Schlüsselbund-Abfrage aus (anderes Signatur-Ich) → nicht unbeaufsichtigt laufen lassen.
  Offen: Notarisierung, öffentlicher Name/Menüleisten-Symbol, Parakeet auch auf dem Mac (aktuell nur Apple-Engines).
- 2026-12-12 (gleiche Sitzung): **Windows-Gleichstand, v1.2.0** (Mac Info.plist ebenfalls 1.2.0). Core: `Modes.cs` (Modi, `TextRules` = gleiche Regeln wie Mac),
  `History.cs` (`Vault` + `IProtector`, Verlauf, Speicherdauer, Neuversuch-Takt), `Meeting.cs` (Modell, ElevenLabs-Diarisierung, Merge/Echo-Filter, md/srt),
  `Updates.cs` (GitHub-Release-Parser, Asset `*-Windows-Setup.exe`, MCP-Schnipsel), `Provider.Local` + `LocalModel` (Parakeet-URL + SHA-256 fest).
  App: `Protector.cs` (DPAPI CurrentUser), `AudioTools.cs` (Stummschalten via CoreAudio, Audiodateien via MediaFoundation, WASAPI-Loopback, Vorlesen via System.Speech),
  `LocalRecognizer.cs` (sherpa-onnx 2.0.4, Download nach %LOCALAPPDATA%\Riffex\models, Entpacken mit Windows-`tar.exe`, Gerätecheck + Geschwindigkeitstest),
  `Meetings.cs` (Controller + Fenster), `Updater.cs` (Download, SHA-256 Pflicht, ProductName-Check, `/VERYSILENT /UPDATE=1` → Installer startet Riffex neu).
  Einstellungen: Allgemein (+Updates, Stummschalten), Erkennung (ohne „Art“-Wahl, Modell entscheidet; Offline-Bereich), Modi, Wörterbuch, Tastenkürzel,
  Meetings, KI-Assistenten, Verlauf, Info. Deinstallation löscht auf Wunsch auch Verlauf/Meetings/Modell. CI grün (68 Tests, Installer, Smoke-Test).
  Mac-CI hat älteres Xcode → SpeechAnalyzer-Code hinter `#if canImport(FoundationModels)`.
  NICHT von Hand getestet (kein Windows-PC): alles Neue auf Windows, v. a. WASAPI-Meetings, sherpa-Download/-Erkennung, Updater.
- 2026-12-13: **Umbenannt in BoltType** (Jonas' Wahl; „Bolt“ = Blitz, Anlehnung an Blitztext). Markenrecherche: Websuche ohne Treffer für
  „BoltType“, TMview/DPMA/EUIPO von hier nicht erreichbar → Jonas prüft selbst. Domains bolttype.com/.app/.io/.ai waren frei (nicht gekauft).
  Alles umbenannt (Code, Windows-Projekte/Namespaces/Installer, Skripte, CI, Doku), Version **1.3.0**. Intern bleiben Bundle-ID
  `com.jojuworld.murmel`, Ordner `Application Support/Murmel`, Swift-Targets `Murmel`/`murmel-mcp` (Freigaben + Keys bleiben).
  Windows: Daten jetzt `%APPDATA%\BoltType`, Keys `BoltType:apikey.*` (keine Migration – es gab noch keine Windows-Installation).
  Feedback-Worker kennt App-Id `bolttype` (riffex bleibt gültig), deployt 2026-12-13. Release v1.3.0 (DMG + Windows-Setup) liegt im privaten Repo. Claude-Code-MCP `riffex` → `bolttype`.
  Design: „Onyx“ statt flachem Schwarz – Graphit mit leichter Kühle, weiches Licht von oben, Kante als Lichtverlauf (`DS.onyxTop/onyxBottom/hairline`,
  Windows `Theme.Glass/Card/Hairline` als Verläufe).
