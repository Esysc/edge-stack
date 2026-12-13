# VS Code: Cline / Roo Code (OpenAI Compatible)

Settings → API Configuration:

| Field | Value |
|---|---|
| API Provider | OpenAI Compatible |
| Base URL | `https://api.colibri.example.com/v1` |
| API Key | the contents of `~/.config/colibri/api-key` |
| Model ID | `qwen4-35b-a3b-colibri` |
| Context Window | `65536` |

Cline/Roo run in the extension host (Node), so no CORS is involved and the
Bearer key works directly. Do not point them at the UI host; it is behind the
interactive MFA portal.
