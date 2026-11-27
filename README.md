# listmonk: graceful shutdown tests

Shell scripts that test how [listmonk](https://github.com/knadh/listmonk) behaves when its container is stopped in the middle of sending a campaign: whether it exits cleanly within Docker's 10-second grace period, and whether the campaign's saved progress (`sent`, `last_subscriber_id`) matches what the mail server really received, so a restart neither skips nor re-sends anyone.

Each script starts Postgres 17 and [Mailpit](https://github.com/axllent/mailpit) (with no message cap), installs listmonk into the database, seeds subscribers and a running campaign, stops the app, then compares the database with Mailpit's inbox.

## Scripts

| Script | What it does |
|---|---|
| `scripts/rolling-stop.sh <image> <puid\|default> <subscribers> <stops>` | Stops the app mid-campaign `<stops>` times, a fresh container each time like a rolling update, then lets a last container finish. Prints exit code, stop time, DB vs Mailpit after each stop, and the final duplicate and missing counts. `RATE` slows the send rate to make the drain longer; `CMD` replaces the container command |
| `scripts/slow-shutdown.sh <image> <puid\|default> <subscribers>` | Freezes the mail server (`docker pause` on Mailpit) mid-campaign, then stops the app, to see what happens when in-flight sends can't finish inside the grace period |
| `scripts/startup-window.sh <image> <puid\|default> <subscribers>` | Stops a fresh container 0.05 to 0.2 s after it starts while a campaign is running, nine times |
| `scripts/run-all.sh <image> [subscribers]` | All of the above, as the default user and as `PUID`/`PGID` 1000 |
| `scripts/build-image.sh <src-dir> <tag>` | Builds an image from a listmonk source tree with its own Dockerfile and entrypoint, reusing a built admin frontend (`ADMIN_DIST`) |

Running as `PUID=1000` matters because the official entrypoint then starts listmonk through `su-exec`, which changes who receives the signal.

## What the tests found on upstream listmonk

On listmonk at `e735e0b` (3,000 subscribers, 300 messages/s, two stops):

- **Default user:** `docker stop` takes 0.4 s and listmonk exits with 143 (killed by SIGTERM, no handler). The campaign's saved progress stayed at `sent=0` while Mailpit had already received 793 and then 799 messages, so each restart sent them again: **1,592 duplicate emails** for 3,000 subscribers.
- **`PUID=1000`:** the entrypoint shell is PID 1 and doesn't pass SIGTERM on, so Docker waits the full 10 s and kills it (exit 137, 10.3 s per stop). With this small campaign it happened to finish within those 10 s, so there were no duplicates, but a larger one would be cut off mid-send.

A fix needs a SIGTERM handler that stops new sends, waits for in-flight ones within a timeout, saves the real progress, and exits 0; an entrypoint that `exec`s listmonk (or an init such as tini) so the signal arrives; and, on Kubernetes, a deployment strategy that doesn't run the old and new pods against the same campaign at once.

## Requirements

Docker, `curl`, `bc` and Python 3. Mailpit's API is published on `127.0.0.1:18025` during a run.
