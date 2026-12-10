# Seerr

Request app: family members ask for a movie or show themselves, instead of
asking Tony. A request goes to Radarr (movies) or Sonarr (TV) once an admin
approves it. Seerr is the successor to Overseerr and Jellyseerr; Overseerr is
archived.

- Stack: `docker-compose.yml`. Image pinned to `ghcr.io/seerr-team/seerr:v3.5.2`
  (the `seerr/seerr` Docker Hub image has the same tag). No secrets in the file.
- Runs on svp01docker01 as Portainer stack `seerr`, port 5055 (LAN only). The
  family address is made with Home Control: service `requests` ->
  `svp01docker01:5055`, http.
- Data is the `seerr-config` volume (`/app/config`): settings, users, requests.
  Back it up with the svp01docker01 VM in the nightly Proxmox backup to PBS.
- Upgrade: change the image tag on purpose, merge, and let Portainer redeploy.
  Read the release notes first; they list security fixes.

## Setting it up (technical)

!!! info "Who this section is for"
    One-time setup, done by Tony in the web wizard at
    `http://192.168.1.231:5055` before the family address is shared. Nothing
    here goes in the repository.

1. Plex (media server): sign in with the Plex account that owns Morris Media.
   Server `192.168.3.71` (mac-plex), port `32400`, SSL off. Sync libraries and
   tick the movie and TV libraries. Run one manual scan.
2. Radarr (movies): server name `Radarr`, hostname `192.168.0.48`, port
   `7878`, SSL off, **Default** on, **4K server** off. API key: Radarr
   Settings > General > Security (copy it; never paste it into a file). Quality
   profile `Remux 2160p (Combined)` (id 8). Root folder `/mnt/media/movies`.
   Minimum availability: Released (our suggestion). Enable Scan and Enable
   Automatic Search.
3. Sonarr (TV): server name `Sonarr`, hostname `192.168.3.215`, port `8989`,
   SSL off, **Default** on, **4K server** off. API key: Sonarr Settings >
   General > Security. Quality profile `WEB-2160p (Combined)` (id 9). Root
   folder `/mnt/media/tv`. Season folders on. Enable Scan and Enable Automatic
   Search.
4. Users: keep "Enable New Plex Sign-In" on, so anyone with access to Morris
   Media can sign in. Requests wait for admin approval unless a user has the
   Auto-Approve permission (Users > [name] > Permissions). Decide per user.
5. General: set the Application URL to the family address once Home Control has
   made it.
6. Notifications: optional. Seerr supports email, Discord, ntfy, Telegram and
   others (Settings > Notifications). None are set up yet.

Checks: `http://192.168.1.231:5055/api/v1/settings/public` answers with JSON;
the container's health shows `healthy` in Portainer.

## When something goes wrong

- The site does not load: check the stack in Portainer is running, then
  `docker logs seerr` on svp01docker01.
- Plex sign-in fails: check mac-plex is on and Plex answers at
  `http://192.168.3.71:32400/identity`.
- A request is approved but nothing downloads: check the Radarr or Sonarr
  connection under Settings > Services. The API key is the usual cause.
- Permission denied in the logs: the volume must be writable by UID 1000.
- Banner saying `/app/config` "was not configured properly" on a new volume: a
  false alarm. Docker copies the image's marker file `DOCKER` into an empty named
  volume, and Seerr reads it as "nothing mounted". Remove it once with
  `docker exec seerr rm /app/config/DOCKER`.
