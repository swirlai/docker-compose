<img src="https://docs.swirlaiconnect.com/images/swirl-galaxy-logo.svg" alt="SWIRL" width="220">

# SWIRL Enterprise Edition

**Notice:** this repository is commercially licensed. A valid license key is required for use.
Please contact [hello@swirlaiconnect.com](mailto:hello@swirlaiconnect.com) for more information.

There are two ways to run SWIRL Enterprise from this repository:

1. **[Quick Start (evaluation)](#quick-start-evaluation)** — a local install on a Mac or Linux workstation, running in minutes.
2. **[Production deployment](doc/setup-instructions.md)** — a Linux VM with systemd, TLS ingress, and DNS.

See [Monitoring and Logs](#monitoring-and-logs) for watching either kind of deployment.

Product documentation lives at [docs.swirlaiconnect.com](https://docs.swirlaiconnect.com/) — see the [Installation Guide](https://docs.swirlaiconnect.com/Installation) and [Quick Start](https://docs.swirlaiconnect.com/Quick-Start-Enterprise).

# Quick Start (evaluation)

```sh
git clone https://github.com/swirlai/docker-compose swirl-enterprise-compose
cd swirl-enterprise-compose
cp env.example .env
```

Edit `.env` and set the REQUIRED values: `SWIRL_LICENSE` (the signed license JSON from SWIRL), `ADMIN_PASSWORD`, `SQL_USER`, and `SQL_PASSWORD`. Also give the deployment its own `SECRET_KEY` (`echo "SECRET_KEY=\"$(openssl rand -hex 32)\"" >> .env`). With `docker compose up -d` this step is required: a new installation without a `SECRET_KEY` is stopped before SWIRL starts, and `docker compose logs swirl-init` says why. The service scripts (`scripts/install.sh`, `scripts/swirl-service.sh`) add one themselves at the first start. To enable the MCP server, also set `MCP_ENABLED=true` and `SWIRL_MCP_TOKEN`.

```sh
docker compose pull
docker compose up -d
docker compose logs -f swirl-init   # watch the one-time database setup complete
```

Then open [http://localhost:8000/galaxy/](http://localhost:8000/galaxy/) and log in as `admin` with the `ADMIN_PASSWORD` you set.

# Search-only mode

Search-only mode runs SWIRL's search, ranking, de-duplication and version clustering without a language model service. The `ollama` container is not started, the chat and Assistant features are hidden, and the shipped Ollama AI Providers are kept inactive. It suits a license that has neither the chat API nor the Semantic Cache.

One setting in `.env` controls it:

| `SWIRL_SEARCH_ONLY` | Result |
|---|---|
| `auto` | On when `SWIRL_LICENSE` has neither `chat_api` nor `cache`. This is what `env.example` ships. |
| `True` | Always on, whatever the license says. Use it when the license is not in `.env` yet. |
| `False` | Always off, whatever the license says. |
| unset or empty | Off. An install upgraded from an earlier bundle keeps its full stack until you add the line. |

An explicit `True` or `False` wins over the license; the license is read only for `auto`. The application reads the same variable with the same rules, so the containers and the application agree.

**Turn it on for an existing install.** Add one line to `.env`, then restart:

```sh
echo 'SWIRL_SEARCH_ONLY=True' | sudo tee -a .env && sudo systemctl restart swirl
sudo docker rm -f swirl_ollama
```

The restart stops every container and starts the stack with the `search-only` profile in place of `svc`, so `swirl_ollama` is not started again; the second command removes the stopped container, because Compose does not remove a service that is simply no longer selected. If you start SWIRL by hand instead of the service, set `COMPOSE_PROFILES="search-only,db,setup"` in `.env` (in place of `svc,db,setup`) and run `docker compose up -d`.

**Go back.** Set the line to `SWIRL_SEARCH_ONLY=False` (or delete it), restart the service, then re-activate the Ollama providers the mode switched off:

```sh
sudo systemctl restart swirl
sudo docker compose exec swirl python manage.py search_only_sync --restore
```

This needs Docker Compose 2.20.2 or later (swirl's dependency on `ollama` is marked `required: false`).

# Monitoring and Logs

**Quick Start (docker compose)** — from this directory:

```sh
docker compose logs -f              # all services, follow
docker compose logs -f swirl        # the SWIRL app only
docker compose logs swirl-init     # one-time database setup
docker compose logs swirl-job      # one-time seed/config job
```

**Application log files** — bind-mounted to `logs/` in this checkout, so you can tail them directly on the host:

```sh
tail -f logs/django.log                  # web/API server
tail -f logs/celery-search-worker.log    # federated search execution
```

Also present: `celery-pagefetch-worker.log`, `celery-interactive-worker.log`, `celery-maintenance-worker.log`, `celery-healthcheck-worker.log`, and `celery-beats.log`.

**Production (systemd service)**:

```sh
sudo journalctl -f -u swirl
```

**In the browser**: administrators can watch live logs in the Business Console [Log Viewer](https://docs.swirlaiconnect.com/Admin-Guide#log-viewer).

# Installation

## System Requirements

### Linux

- **OS:** Linux platform (Ubuntu, RHEL)
- **Storage:** 500 GB available space
- **Docker**: v28 or later
- **Processor and memory:** choose a size:

| Size | vCPUs | Memory | What it is for |
|---|---|---|---|
| Minimum | 8 | 16 GB | Evaluation or a small team |
| Recommended | 16 | 32 GB | Runs the default configuration with headroom |
| Large deployments | 32 | 64 GB | Room to raise the worker settings for heavier use |

How many searches SWIRL runs at the same time is set by its worker settings in `.env`, not by the host size alone; the defaults are the same at every size. A larger host gives those workers more room, and lets you raise them.

Choose 32 GB of memory or more if you use the local AI models that come with SWIRL. On a physical server, count hardware threads as vCPUs.

### MacOS

- **OS:** MacOS 14.5 Sonoma or later
- **Processor:** Apple Silicon (M1 or later)
- **Memory (RAM):** 8 GB minimum (16 GB recommended)
- **Storage:** 100 GB of available disk space for installation
- **Docker**: v27.3.1 or later

# Production Setup Documentation
- [Production Deployment (Linux VM + systemd)](doc/setup-instructions.md)
- [Downloading SWIRL Enterprise](doc/downloading-swirl-enterprise-docker-environment.md)
- [Description of Docker Support Installation Script](doc/docker-package-setup-ubuntu.md)
- [Details of Setting up the SWIRL Service](doc/service-setup.md)
  - [TLS Scenarios](doc/service-setup.md#tls-scenarios)
    - [No TLS](doc/service-setup.md#no-tls)
    - [Bring Your Own Certificate (BYOC)](doc/service-setup.md#bring-your-own-certificate-byoc)
    - [TLS Configuration with Let's Encrypt & Certbot (optional)](doc/service-setup.md#tls-configuration-with-lets-encrypt--certbot-optional)
  - [License](doc/service-setup.md#licensing)
  - [Database](doc/service-setup.md#database)
    - [PostgreSQL](doc/service-setup.md#postgresql)
  - [Connecting SWIRL to the Enterprise](doc/service-setup.md#connecting-swirl-to-the-enterprise)
    - [Connecting to Microsoft IDP](doc/service-setup.md#connecting-to-microsoft-idp)
    - [Connecting to Google IDP](doc/service-setup.md#connecting-to-google-idp)
- [Controlling SWIRL Service](doc/controlling-swirl-service.md)
- [Upgrading to a New Release](doc/upgrading.md)
- [Configuring the SWIRL MCP Server (optional)](doc/mcp-setup.md)

# SWIRL Documentation

[Overview](https://docs.swirlaiconnect.com/) | [Quick Start](https://docs.swirlaiconnect.com/Quick-Start) | [User Guide](https://docs.swirlaiconnect.com/User-Guide) | [Admin Guide](https://docs.swirlaiconnect.com/Admin-Guide) | [M365 Guide](https://docs.swirlaiconnect.com/M365-Guide) | [Developer Guide](https://docs.swirlaiconnect.com/Developer-Guide) | [Developer Reference](https://docs.swirlaiconnect.com/Developer-Reference) | [AI Search Guide](https://docs.swirlaiconnect.com/AI-Search.html) | [AI Search Assistant Guide](https://docs.swirlaiconnect.com/AI-Search-Assistant.html)

# Support

For general support, please use the private Slack or Microsoft Teams channel connecting SWIRL and your company.
To report an issue please [create a ticket](https://swirlaiconnect.com/support-ticket).
