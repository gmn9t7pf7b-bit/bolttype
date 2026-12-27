# Orbinkle

**Sprechen statt tippen – auf macOS und Windows.** Taste halten, sprechen, loslassen: Der Text steht dort, wo dein Cursor ist.
Eine kleine Kugel zeigt, dass Orbinkle zuhört. Bis Version 1.5.1 hieß die App BoltType.

## Installieren

### macOS (ab macOS 14, Apple Silicon und Intel)
Programm **Terminal** öffnen, einfügen, Enter:
```bash
curl -fsSL https://raw.githubusercontent.com/gmn9t7pf7b-bit/bolttype/main/install.sh | bash
```

### Windows (10 ab 1809 und 11)
**PowerShell** öffnen, einfügen, Enter – ohne Administratorrechte:
```powershell
irm https://raw.githubusercontent.com/gmn9t7pf7b-bit/bolttype/main/install.ps1 | iex
```

Beide Befehle laden die aktuelle Version, prüfen die Prüfsumme, installieren und starten Orbinkle. Der gleiche Befehl aktualisiert auch.

### Oder als Datei
| | Download |
|---|---|
| macOS | [Orbinkle-macOS.dmg](https://github.com/gmn9t7pf7b-bit/bolttype/releases/latest/download/Orbinkle-macOS.dmg) |
| Windows | [Orbinkle-Windows-Setup.exe](https://github.com/gmn9t7pf7b-bit/bolttype/releases/latest/download/Orbinkle-Windows-Setup.exe) |

Orbinkle ist noch nicht bei Apple und Microsoft signiert. Bei Downloads über den Browser fragt das System deshalb einmal nach:
macOS → Systemeinstellungen → Datenschutz & Sicherheit → „Trotzdem öffnen“. Windows → „Weitere Informationen“ → „Trotzdem ausführen“.
Mit den Befehlen oben entfällt das in der Regel. Verwaltete Firmenrechner und die „Intelligente App-Steuerung“ von Windows 11 können unsignierte Programme trotzdem sperren.

## Einrichten
1. Orbinkle starten, die Einstellungen öffnen sich auf „Erkennung“.
2. Anbieter wählen (ElevenLabs, OpenAI, Google Gemini, Groq oder eigener) und deinen API-Key einfügen – oder **„Auf dem Gerät“** wählen: offline, ohne Konto, ohne Kosten.
3. Mac: Mikrofon und Bedienungshilfen erlauben. Windows: Mikrofon für Desktop-Apps erlauben.

| | macOS | Windows |
|---|---|---|
| Halten zum Sprechen | rechte ⌘ | rechte Strg |
| Starten / Stoppen | ⌃⌥D | Strg+Alt+D |
| Abbrechen | Esc | Esc |

## Was es kann
- Live-Erkennung, Modi mit eigenem Kürzel (aufräumen, übersetzen …), Wörterbuch und Ersetzungen
- Meetings mit Personen, Zusammenfassung und Export, Audiodateien in Text
- Offline-Erkennung auf dem Gerät
- Rückfragen von KI-Assistenten per Sprache beantworten (MCP: Claude Code, Codex, Gemini CLI, OpenCode)

## Datenschutz
Keine Telemetrie. Dein Ton geht nur an den Anbieter, den du auswählst, oder bleibt auf dem Gerät. API-Keys liegen im
Schlüsselbund bzw. in der Windows-Anmeldeinformationsverwaltung, der Verlauf ist verschlüsselt. Mehr: [SECURITY.md](SECURITY.md)

## Lizenz
Kostenlos nutzbar, auch beruflich. Verändern nur mit schriftlicher Erlaubnis – siehe [LICENSE](LICENSE). Der Quellcode ist nicht öffentlich.

---
**English:** Hold a key, speak, release – Orbinkle types the text where your cursor is. Use the one-line installers above. Bring your own API key
or use on-device recognition. The UI is currently in German.
