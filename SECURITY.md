# Sicherheit / Security

Bitte melde Sicherheitslücken **nicht** als öffentliches Issue, sondern über „Security → Report a vulnerability“
in diesem Repository oder in der App über „Feedback senden → Sicherheit“.

Please report vulnerabilities privately (Security tab → “Report a vulnerability”, or in the app: Feedback → Security).

- API-Keys liegen nur im macOS-Schlüsselbund bzw. in der Windows-Anmeldeinformationsverwaltung.
- Verlauf und Meetings werden nur verschlüsselt und nur so lange wie eingestellt gespeichert.
- Der lokale MCP-Server lauscht nur auf `127.0.0.1` und verlangt ein zufälliges Token.
- Keine Telemetrie. Ton geht nur an den Anbieter, den du auswählst – oder bleibt mit der Offline-Erkennung auf dem Gerät.
