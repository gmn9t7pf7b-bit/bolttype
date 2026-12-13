# Sicherheit / Security

Bitte melde Sicherheitslücken **nicht** als öffentliches Issue, sondern über
„Security → Report a vulnerability“ (GitHub Private Vulnerability Reporting) in diesem Repository.

Please report vulnerabilities privately via GitHub's “Report a vulnerability” (Security tab), not as a public issue.

## Was BoltType schützt / threat model
- API keys: only in the OS credential store (macOS Keychain, Windows Credential Manager).
- Local MCP server: 127.0.0.1 only, random 256-bit bearer token in a per-user file, Host/Origin checks against
  DNS rebinding and browser requests, request size limits. Other programs running as **the same user** can read the
  token file – that is the OS trust boundary BoltType relies on.
- Network: https/wss only (http only for localhost endpoints), no redirects with keys, provider error texts filtered.
- No telemetry, no audio written to disk, history kept in memory only.
