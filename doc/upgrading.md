# Upgrading SWIRL Enterprise (Docker Compose)

A release is upgraded with its bundle, not only with its images. The bundle carries the Compose file and the start scripts that belong to the release; an upgrade that changes only the image version keeps the old ones.

These steps are for an installation that runs as the `swirl` service, set up with `scripts/install.sh`. Work in the SWIRL directory. They were run in this order on a 5.0.0.1 installation upgraded to 5.1.0.0.

Before you start, read the upgrade notes of the release you are moving to.

## Steps

### 1. Stop SWIRL

```bash
sudo systemctl stop swirl
```

### 2. Replace the bundle files

Unpack the new bundle over the SWIRL directory:

```bash
tar xzf <new-bundle>.tar.gz -C <swirl-directory>
```

An archive downloaded from GitHub (a tag or release `.tar.gz`) holds the files inside a folder named after the release, such as `docker-compose-5_1_0_0`. Unpack that one with `--strip-components=1`, or the files land in a new folder and the installation keeps its old ones:

```bash
tar xzf v5_1_0_0.tar.gz --strip-components=1 -C <swirl-directory>
```

Check with `ls <swirl-directory>`: there must be no `docker-compose-5_1_0_0` folder in it.

If the directory is a clone of this repository, check out the tag of the new release instead.

`.env`, `uploads`, the certificates and `backups` are not part of the bundle and stay as they are.

### 3. Set the new version in `.env`

Set `SWIRL_VERSION` and `TIKA_VERSION` to the new release, for example:

```bash
SWIRL_VERSION=v5_1_0_0
TIKA_VERSION=v5_1_0_0
```

Without this change the next start runs the old images again. Between 5.0 and 5.1 no other line in `.env` has to change. `env.example` in the new bundle lists the optional settings that are new.

### 4. Pull the new images

```bash
sudo ./scripts/install-docker-images.sh
```

If the pull is refused, sign Docker in again with `sudo ./scripts/docker-login.sh`.

### 5. Back up

```bash
sudo ./scripts/backup.sh
```

Use the script of the new bundle, which step 2 put in place. It dumps the database as it is before the upgrade, copies the SWIRL directory, writes an encrypted archive to `backups/`, and then starts SWIRL. The archive is encrypted with `ENCRYPTION_PASSWORD`, or with `ADMIN_PASSWORD` when that is not set.

Do not use the backup script of the 5.0 bundle for this step. It signs in to the database as `postgres` whatever `SQL_USER` says, and when that fails it leaves SWIRL stopped.

### 6. Watch the first start

The backup script has started SWIRL on the new release. The first start applies the database migrations and takes a few minutes.

```bash
sudo journalctl -u swirl -f
sudo docker logs swirl_app_init
sudo docker ps
```

The upgrade is done when `swirl_app` reports `healthy`.

## What to expect

- Users, SearchProviders, AI Providers, searches, branding and uploaded logos are kept.
- The data volumes (`swirl_db_data`, `swirl_qdrant_data`, `swirl_seaweed_data`) are kept. Do not run `docker compose down -v` or `scripts/swirl-destroy.sh` during an upgrade: both delete data.
- A stopped `swirl_app_job` container from the old release can stay behind. It does no harm.
- From 5.0 to 5.1: documents that were saved to the Semantic Cache on 5.0 and never indexed are indexed after the upgrade, because the 5.1 start script starts the worker for the `corpus` queue.

## If the installation is started with `docker compose up -d`

Do steps 2 and 3, back up the database, then:

```bash
docker compose pull
docker compose up -d
```
