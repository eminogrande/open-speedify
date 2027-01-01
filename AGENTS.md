# Open Speedify — Agent / LLM Playbook

Instructions for any AI agent adding a new VPS relay to an existing Open Speedify installation.

## Rules

- **Never commit `relays.json`** (gitignored, `chmod 600`) or hardcode any VPS IP, cert pin, or token into tracked files.
- **Never rebuild `SpeedbondBar.app`** just to add or change a server — it reads `relays.json` dynamically every 1.5s.
- **Never overwrite an existing service on UDP 443** (e.g., Caddy/Nginx HTTP/3). `deploy-relay.sh` automatically checks UDP `:443` and falls back to UDP `:4545` if `:443` is in use.

## Add a New VPS Relay (Standard Flow)

Given a VPS SSH target (e.g., `root@203.0.113.10`) and friendly label (e.g., `"🇰🇪 Nairobi"`):

1. Deploy the relay and auto-register it in local `relays.json` (no Go needed):
   ```bash
   ./deploy-relay.sh root@203.0.113.10 "🇰🇪 Nairobi"
   ```
   Or on the VPS itself: `curl -fsSL https://raw.githubusercontent.com/eminogrande/open-speedify/main/install.sh | bash -s -- relay`, then `speedbond join <code>` on the client.
   - Custom SSH key / avoid `Too many authentication failures` with `ssh-agent`:
     ```bash
     SSH_OPTS="-i ~/.ssh/my_key -o IdentitiesOnly=yes" ./deploy-relay.sh root@203.0.113.10 "🇰🇪 Nairobi"
     ```
   - Explicit UDP port (optional 3rd arg, defaults to `443`, or `4545` if `443` is busy):
     ```bash
     ./deploy-relay.sh root@203.0.113.10 "🇰🇪 Nairobi" 4545
     ```
2. Verify reachability and compare latency across all configured servers:
   ```bash
   ./speedbond pick
   ```
   - If the new server shows `FAIL` (`context deadline exceeded`) while `systemctl status speedbond-relay` is `active`, check the **cloud provider firewall / security group** (Hetzner Cloud Firewall, Vultr Firewall, AWS Security Group, Oracle Ingress Rules) and allow inbound **UDP 443** (or **UDP 4545**).
3. Confirm in `SpeedbondBar` (`🔧 More ▸ 🌍 Server`):
   - `⚡ Auto (Fastest)` automatically tests all servers in `relays.json` and connects to the lowest-RTT healthy server on Turn ON.
   - Users can also manually pin any server in `🔧 More ▸ 🌍 Server` (toggle OFF → ON to switch active sessions).

## Native Linux Client & TUI (`speedbond`)

For setting up the native Linux client, `speedbond` interactive TUI, multi-Wi-Fi (Alfa + laptop Wi-Fi) and USB phone tethering on Debian/Ubuntu/Linux, follow **[`skills/open-speedify-linux/SKILL.md`](skills/open-speedify-linux/SKILL.md)**.

## Manual `relays.json` Format

See [`relays.example.json`](relays.example.json). Each entry supports:
- `name`: display label with flag emoji (e.g. `"🇩🇪 Nuremberg"`)
- `server`: `IPv4:port`
- `pin`: SHA-256 hex digest of `/etc/speedbond/relay.crt` (DER)
- `token`: shared secret from `/etc/speedbond/environment` (or `token_keychain` on macOS)

# How to answer Emin

Emin has ADHD. Long text is unreadable. Chaos is a failure.

## The format — exactly this, nothing else

1. Optional **TL;DR** — one line, only if the table has more than 6 rows.
2. **ONE table. Only one.** Numbered 1..n. No second table, no bullet list, no prose.
3. Exactly two content columns: `# | Item | What I suggest`.
   - **Item** = a short title, a few words.
   - **What I suggest** = one plain sentence, 10 words or fewer. No jargon, no file
     names, no commit hashes. Emin must be able to answer yes or no.
4. **Every row must carry a proposal.** Never a status-only row.
   Only list what needs Emin's decision. Finished work is never shown.
5. Max 10 rows by default. More only when Emin asks for the full list.
   If a suggestion needs more than 10 words, split it into more rows.
6. One line before the table may say what is already done, under 10 words.
7. Last line: **Next:** one short action. Nothing after it.

## Hard bans

- No "Status" column. No status-only rows.
- No open-ended questions. A question is a row whose suggestion contains the options.
- No text walls, no intro paragraph, no recap of what I just did.
- No logs, diffs or command output. Summarize in the cell, offer the raw text.
- No questions about harmless leftovers. Ask only when the answer changes something.
- No filler: no "Great question", no restating the question, no pep talk.

## Code work

Read once, find root cause, reuse stdlib, smallest diff, no new abstractions, keep security,
add 1 test. Push changes straight to main, no pull requests. Batch tool calls. Normal prose in docs and commits. Big independent tasks: split
into parallel background workers, stay responsive.

