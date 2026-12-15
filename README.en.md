# OpenCode Usage

> **English** · [Español](README.md)

A [DankMaterialShell](https://danklinux.com/) plugin that shows your local
[OpenCode](https://opencode.ai) spending in the bar and in a detailed popout
panel: tokens and cost for today, the last 7 days and the current month, a
recent usage chart, providers, models, and your **OpenCode Go** subscription
limits.

Everything is read locally, except the request to `opencode.ai` for your
OpenCode Go subscription limits: on every refresh the plugin reads the Go key
from `auth.json` and sends it to that endpoint. No account, no telemetry, and
the plugin never stores your API key.

## Screenshot

![Plugin panel](screenshot.png)

## Features

- Bar pill with today's token usage (turns red when today's cost passes a
  configurable threshold). Can show today's cost instead.
- Cost comes from what OpenCode records; when that field is `0` (OpenCode ≥ 2.2)
  it is estimated from token counts and the models.dev prices OpenCode caches in
  its own database.
- Popout panel with:
  - Summary cards: tokens (7D), cost (7D) and number of models.
  - Share line: today / 7D / current month as a percentage of total usage.
  - Provider breakdown with progress bar.
  - Recent usage chart for the last 7 days with per-day hover details.
  - **OpenCode Go limits**: rolling (5 h), weekly and monthly percentages with a
    reset countdown; the rolling limit also shows the local replies and Go tokens
    for that same 5-hour window.
- Spanish translations included (`translations/es.json`).

## Requirements

| Requirement | Purpose |
| --- | --- |
| DankMaterialShell `>= 1.5.0` | Host shell |
| `sqlite3` | Read `opencode.db` |
| `jq` | Parse JSON |
| `curl` | Fetch OpenCode Go limits |
| `base64`, `gzip` | Decompress the models.dev pricing catalog |
| [OpenCode](https://opencode.ai) with local usage | Source of the data |

## Install

Copy this directory into your DMS plugins folder:

```sh
cp -r opencodeUsage "${XDG_CONFIG_HOME:-$HOME/.config}/DankMaterialShell/plugins/"
```

Then open **DankMaterialShell Settings → Plugins** and enable **OpenCode Usage**.
Add the widget to a bar from the bar configuration.

## Data sources

The plugin reads two local files, both owned by the OpenCode CLI:

| Data | Source |
| --- | --- |
| Tokens, cost, chart, providers, models | `~/.local/share/opencode/opencode.db` (read-only) |
| OpenCode Go limits | `~/.local/share/opencode/auth.json` → `https://opencode.ai/zen/go/v1/usage` |

- The database is opened in read-only mode and never modified.
- Usage windows are computed from each assistant message timestamp, so a session
  that spans several days is attributed to the day the tokens were spent.
- Cache read/write tokens are included in the totals.
- The API key is read at fetch time and passed through a temporary file with
  `0600` permissions that is removed immediately. It is never logged, stored, or
  committed.

Override the data directory with `OPENCODE_DATA_DIR` if your OpenCode install
lives elsewhere.

## How it works

```text
opencode CLI ──► opencode.db ──┐
                               ├──► fetch-usage.sh ──JSON──► plugin state ──► widget
auth.json ──► opencode.ai API ─┘
```

1. The daemon runs `fetch-usage.sh` every `refreshInterval` seconds.
2. The script queries the database and (when a key exists) the OpenCode Go usage
   endpoint, then writes a single JSON object to the plugin state.
3. The widget renders that state. If there is no API key or the request fails,
   it falls back to local data and shows the reason (`No API key`,
   `Limits unavailable`, etc.).

## Settings

| Setting | Default | Description |
| --- | --- | --- |
| Refresh Interval | `60` | How often to re-read the database and query opencode.ai limits (15–300 s) |
| Show Cost in Bar | `false` | Show today's cost in the bar instead of tokens |
| Daily Cost Alert | `0` | Turn the bar pill red when today's cost reaches this amount (`0` disables) |

## Translations

UI strings live in `translations/<locale>.json`. English is the built-in
fallback; a Spanish translation is included. Contributions welcome.

## Privacy

- No data leaves your machine except the request to `opencode.ai` for your own
  subscription limits, authenticated with your own key.
- The plugin does not embed, transmit or persist any credential.

## Changelog

See [CHANGELOG.md](CHANGELOG.md).

## License

MIT — see [LICENSE](LICENSE).

## Author

Daniel Ferrada.
