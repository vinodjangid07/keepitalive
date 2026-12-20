# KeepItAlive (Supabase)

A lightweight, zero-dependency Windows PowerShell tool that sends a tiny read-only ping to your free-tier Supabase portfolio projects in the background so they don't pause from inactivity.

- **No extra installs** — pure PowerShell + built-in Windows Task Scheduler.
- **No duplicate pings** — remembers each project's last successful ping in `state.json` and skips anything pinged within `minIntervalHours` (default `24` hours).
- **Handles slow Wi-Fi on boot** — waits and retries up to `networkWaitSeconds` (`180`s) before giving up.
- **Private by design** — `projects.json`, `state.json`, and `history.log` are in `.gitignore`.
- **Configurable notifications** — runs hidden at logon and sends a Windows toast summary (enabled for success, skipped, and failure by default; toggle any of them in `projects.json`).

---

## Setup (2 minutes)

### 1. Create your project list
Copy `projects.example.json` to `projects.json`:

```powershell
Copy-Item .\projects.example.json .\projects.json
```

Open `projects.json` and add your Supabase projects:

```json
{
  "minIntervalHours": 24,
  "maxIntervalHours": 120,
  "networkWaitSeconds": 180,
  "requestTimeoutSeconds": 15,
  "notifications": {
    "enabled": true,
    "onSuccess": true,
    "onSkipped": true,
    "onFailure": true
  },
  "schedule": {
    "hourlyCheckEnabled": true,
    "hourlyIntervalHours": 1
  },
  "projects": [
    {
      "name": "My Portfolio App",
      "url": "https://abcdefg.supabase.co",
      "anonKey": "sb_publishable_...",
      "table": "posts",
      "enabled": true
    }
  ]
}
```

- `table` *(recommended)*: name of any table readable by the `anon` key. The tool runs `GET /rest/v1/<table>?select=*&limit=1`, which reliably counts as database activity.
- If `table` is omitted, it falls back to `GET /rest/v1/`.
- You can also provide an optional `pingPath` (e.g. `"/rest/v1/rpc/ping"`) to override the URL path.
- Set `"enabled": false` to temporarily skip a project without deleting it.
- To add, edit, or remove projects later, just edit `projects.json` — no code changes needed.

### 2. Enable automatic startup
Run this once (no admin rights required):

```powershell
powershell -ExecutionPolicy Bypass -File .\setup-startup.ps1
```

This creates:
- `KeepItAlive-Supabase` — runs silently 30 seconds after you log in (`-FromLogon`, sends at most **one** `"Skipped"` notification per day even if you restart multiple times).
- `KeepItAlive-Supabase-Hourly` *(optional, enabled by default)* — checks every `hourlyIntervalHours` (`1`h) while your PC is on so pings fire automatically once the 24h cooldown expires without restarting. It passes `-QuietSkip`, so it stays completely silent while projects are still inside cooldown.

To disable the hourly check (logon-only mode), either set `"hourlyCheckEnabled": false` in `projects.json` and re-run `setup-startup.ps1`, or run:

```powershell
powershell -ExecutionPolicy Bypass -File .\setup-startup.ps1 -DisableHourly
```

To turn everything off later:

```powershell
powershell -ExecutionPolicy Bypass -File .\remove-startup.ps1
```

---

## Check status (one-liner)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "E:\WEB DEVELOPMENT BOOTCAMP 2024\PERSONAL\keepitalive\status.ps1"
```

Or from inside this folder:

```powershell
.\status.ps1
```

You can also view past ping events anytime:

```powershell
Get-Content .\history.log -Tail 20
```

---

## Testing

1. **Preview what would be pinged (no network requests sent):**
   ```powershell
   .\keepalive.ps1 -DryRun
   ```
2. **Force a real ping right now (ignores the 24h cooldown):**
   ```powershell
   .\keepalive.ps1 -Force
   ```
3. **Verify cooldown works (should print `SKIP` for each project):**
   ```powershell
   .\keepalive.ps1
   ```
4. **Check the status table:**
   ```powershell
   .\status.ps1
   ```

---

## What happens if a project is paused or unreachable?

- Other projects still get pinged normally.
- Failed attempts never update `lastSuccess`.
- The failure is logged to `history.log` with a clear label:
  - `PAUSED?` — DNS failed, request timed out, or HTTP 502–504 / 520–530.
  - `AUTH_ERROR` — HTTP 401/403 (check `anonKey` or table RLS policy).
  - `FAIL` — other HTTP or network error.
- You get a Windows toast notification naming the affected project(s).

---

## Backup idea when your PC is off for several days

If you're traveling or your PC is shut down for 5+ days, add a tiny free **GitHub Actions** cron job in a **private** repository using Repository Secrets (`SUPABASE_URL_1`, `SUPABASE_KEY_1`, etc.) so your keys are never committed:

```yaml
name: Supabase KeepAlive Backup
on:
  schedule:
    - cron: "0 9 */3 * *" # Every 3 days at 09:00 UTC
  workflow_dispatch:

jobs:
  ping:
    runs-on: ubuntu-latest
    steps:
      - name: Ping projects
        run: |
          curl -fsS "${{ secrets.SUPABASE_URL_1 }}/rest/v1/${{ secrets.SUPABASE_TABLE_1 }}?select=*&limit=1" \
            -H "apikey: ${{ secrets.SUPABASE_KEY_1 }}" > /dev/null
          # Note: if using a legacy JWT anon key (eyJ...), also add:
          # -H "Authorization: Bearer ${{ secrets.SUPABASE_KEY_1 }}"
```

It costs \$0, runs in the cloud even when your laptop is closed, and uses the exact same harmless read-only request.
