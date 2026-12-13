# VS Code: Cline / Roo Code (OpenAI Compatible)

Settings → API Configuration:

| Field | Value |
|---|---|
| API Provider | OpenAI Compatible |
| Base URL | `https://YOUR-HOST/v1` |
| API Key | the contents of `~/.config/colibri/api-key` |
| Model ID | `qwen4-35b-a3b-colibri` |
| Context Window | `65536` |

Cline/Roo run in the extension host (Node), so no CORS is involved and the
Bearer key works directly. Use `/v1` on the same host as the UI; the UI root
is the MFA page, `/v1` is the key-gated API.
