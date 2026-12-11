# swipterm-root-seed

Small inputs from which the app builds its Linux root image on the device at first launch
(`LinuxRootImageBuilder`). The bundle must never carry a built `root.ext4`: its 64 GiB logical
size makes the installer's free-space pre-flight fail even though the file is sparse.

- `alpine-minirootfs.tar.gz`: Alpine 3.21.0 aarch64 minirootfs (upstream alpine-minirootfs-3.21.0-aarch64.tar.gz).
- `openminis-overlay.tar`: deterministic overlay (OpenMinis `default_mount`, `/var/minis` mountpoints,
  `/etc/minis-root-image`, static `minis-session-exec` helper), built by the production root-image tool.
- `seed.json`: layer order and SHA-256 of each file; layers are applied in listed order.

Packaged into `Minis.app/SwiptermRootSeed/` by `scripts/package_swipterm_root_image.sh`.
