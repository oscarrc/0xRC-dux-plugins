# Docker Control

A Docker manager for the Dux Shell bar. The pill shows how many containers are running; the popout has four tabs for watching and cleaning up Docker.

![Docker Control popout](assets/screenshot.png)

## Tabs

- **Overview**: totals for containers, images and volumes, how much space unused images and volumes take, and a card per running container with live CPU and memory, busiest first. Click a card to jump to that container.
- **Containers**: every container, grouped by compose project. Start, stop, restart, open logs or a shell in your terminal, and remove stopped ones, one at a time or all at once.
- **Images**: biggest first, marked *in use* or *dangling*. Remove single images, prune dangling ones, or prune every image no container uses.
- **Volumes**: size and which containers use each one. Delete unused volumes one at a time or all at once.

Every remove and prune asks first, says what goes and roughly how much space comes back. Images and volumes a container still uses can't be removed from here.

The pill turns amber when a container is unhealthy or restart-looping, and red when Docker isn't reachable.

## Install

Add the registry `https://github.com/oscarrc/0xRC-dux-plugins.git` in Settings → Plugins → Manage Registries, then install **Docker Control** from the plugin browser (or `dms plugins install dockerControl`) and add it to your bar.

Your user needs access to the Docker socket (the `docker` group).

## Settings

- **Docker binary**: `docker` by default, or a full path. Podman's docker-compatible CLI may work but isn't tested.
- **Terminal command**: what Logs and Shell open in; the docker command is appended. Empty means `$TERMINAL -e`.

## How it works

- Everything comes from `docker system df -v --format '{{json .}}'`, one fast call that also says which images and volumes are in use.
- It refreshes on `docker events`, so changes made elsewhere show up straight away, and reattaches if the daemon restarts.
- `docker stats` is only polled while the Overview tab is open.
- Actions run one at a time; a failure shows a toast with Docker's error.

| Button | Command |
|---|---|
| Remove stopped | `docker container prune -f` |
| Prune dangling | `docker image prune -f` |
| Prune unused images | `docker image prune -a -f` |
| Prune unused volumes | `docker volume prune -a -f` (named volumes included) |

## Development

`docker.js` holds the parsing and has tests: `node test/docker.test.mjs [file]`, where the optional file is saved `docker system df -v --format '{{json .}}'` output.

`dms ipc call plugins reload dockerControl` only reloads `DockerControl.qml`. The shell caches the other `.qml` files (`DockerData.qml`, the tabs) until it restarts.

## Credits

Docker logo from [Simple Icons](https://simpleicons.org/) (CC0). Inspired by [DmsDockerManager](https://github.com/LuckShiba/DmsDockerManager).
