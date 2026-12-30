# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

AWS Marketplace pattern that deploys a production-ready [Bluesky PDS](https://github.com/bluesky-social/pds) (Personal Data Server) on AWS. Ships as a CloudFormation template plus a custom AMI:

1. **Custom AMI** built with Packer (Debian 13 "trixie" **arm64 / Graviton**, with Docker, nginx, PHP-FPM, and the PDS Docker image pre-pulled). SSH user `admin` (was `ubuntu` before 2.3.0).
2. **CDK Infrastructure** (Python) that synthesizes to CloudFormation.
3. **Marketplace product** (id `prod-ufpvcz32f2pdq`) — `prod-` style, not the older UUID format.

The deployed stack is intentionally small: a **singleton** Auto Scaling Group (one instance) with a **persistent EBS data volume** that survives instance replacement, fronted by an ALB. There is no Aurora, no Redis, no OpenSearch — PDS uses on-disk SQLite. Other components: VPC, Route53, ACM, SES (with Easy DKIM), Secrets Manager, IAM, CloudWatch.

There is a sibling Terraform wrapper at `../terraform-aws-marketplace-oe-patterns-blueskypds`.

## Upgrade Workflow

For upgrading the upstream PDS version, follow the cross-pattern process in [aws-marketplace-utilities/UPGRADE.md](https://github.com/ordinaryexperts/aws-marketplace-utilities/blob/develop/UPGRADE.md). The blueskypds-specific notes below supplement that doc.

### Blueskypds-specific notes

- **Single version variable.** `PDS_VERSION` in `packer/debian_13_appinstall.sh` controls everything — both the `pdsadmin` script downloaded from `raw.githubusercontent.com/bluesky-social/pds/refs/tags/v$PDS_VERSION/pdsadmin.sh` and the `ghcr.io/bluesky-social/pds:$PDS_VERSION` Docker image pulled at AMI bake time. Bump the variable; that's it. (The image tags are bare-numeric like `0.4.7001`; the git tags and the `pdsadmin.sh` URL prefix a `v`.)
- **Use `goat`, not `pdsadmin`.** Upstream deprecated `pdsadmin` in 0.4.7001. `goat` ships in the PDS image and reads `PDS_ADMIN_PASSWORD` from the container env, so admin commands run as `docker exec pds goat pds admin ...` (account create/list, `create-invites`) without passing the password. `pdsadmin` is still installed for compatibility, but its subcommands are fetched from upstream's `main` branch at run time and will stop working when upstream removes them.
- **Invite codes stay required.** `pds.env` doesn't set `PDS_INVITE_REQUIRED`; unset has always meant required, and since 0.4.7001 the only way to turn invites off is `PDS_UNSAFE_DISABLE_INVITE_CODES=true`, which upstream forbids for internet-facing servers. Don't add it.
- **No GitHub Releases for upstream.** `bluesky-social/pds` does not publish GitHub Releases — `gh release list` returns nothing. Use `gh api repos/bluesky-social/pds/tags --jq '.[].name' | head -20` (or check the dashboard's `foss_latest_version`, which falls back to highest semver-shaped tag).
- **Graviton / arm64.** The packer preinstall is invoked with `--use-graviton`; the recommended instance is `t4g.small`. Don't switch to x86 without also rebuilding the base image / updating recommended instance type in `marketplace_config.yaml`.
- **Singleton + EBS data volume.** `singleton=True` and `use_data_volume=True` on the `Asg` construct. All PDS state (SQLite DB, blob store) lives at `/data/pds` on the EBS volume, symlinked to `/pds`. Replacing the instance does not lose data; resizing the volume forces a reprovision via `AsgDataVolumeSize` change reflected in `user_data.sh`.
- **Secrets are generated in-place.** `/root/check-secrets.py` (baked into the AMI by the packer script) lazily fills three keys into the instance secret on first boot if missing: `pds_jwt_secret`, `pds_admin_password`, `pds_plc_rotation_key_k256_private_key_hex`. The IAM role grants `secretsmanager:UpdateSecret` for this. **Don't pre-populate these secret keys** — let first-boot generation run, or you'll have a chicken-and-egg with the SES Lambda which also writes to the same secret.
- **`.well-known/atproto-did` PHP handler.** nginx fronts `:443` with a self-signed cert and proxies most paths to PDS on `:3000`, but `/.well-known/atproto-did` is handled by a small PHP script (`php-fpm`, PHP 8.4 on Debian 13; nginx uses the version-neutral `/run/php/php-fpm.sock`) that resolves user handles → DIDs via the local PDS xrpc API. Don't remove the PHP block from `user_data.sh` or the nginx site config — handle resolution will break.
- **No network calls at boot.** AWS Marketplace rejected 2.3.0's first submission (SCAN_ERROR) because user data reached external endpoints (a `curl https://<hostname>` wait loop plus `goat relay host request-crawl` to bsky.network). User data may only use IMDS, AWS APIs and the instance's own loopback (the readiness check); everything else (the PDS image included) comes from the AMI, and compose runs with `pull_policy: never`. Unit tests enforce this. The PDS announces itself: `Sequencer.sequenceEvts()` calls `crawlers.notifyOfUpdate()`, which sends `requestCrawl` to each relay in `PDS_CRAWLERS` on repo events, at most every 20 minutes. The `RequestCrawlFromBluesky` parameter sets `PDS_CRAWLERS` (`true` → `https://bsky.network`, `false` → empty). Manual re-request: `docker exec pds goat relay host request-crawl <hostname>`.
- **Health check path.** ALB target group health check is `/xrpc/_health`.

## Development Environment

All development goes through Docker via `docker-compose` so host Python/CDK versions don't matter. **Don't run `cdk` / `packer` directly on the host** — use `make` targets, which wrap `docker compose run`.

Two compose services:
- `devenv` — main dev image (CDK, AWS CLI, taskcat, marketplace.py, etc.). Built from the root `Dockerfile`, which extends `ordinaryexperts/aws-marketplace-patterns-devenv`.
- `ami` — packer image. Built from `packer/Dockerfile`.

`~/.aws` is mounted into the container, so `AWS_PROFILE=...` works:

```bash
AWS_PROFILE=oe-patterns-dev make deploy
```

### First-time setup

`common.mk` is **not** checked in — it lives in `aws-marketplace-utilities` and is downloaded on demand. Before any `make` target works, run:

```bash
make update-common
```

This wgets `common.mk` at the version pinned in the root `Makefile` (currently `1.15.0` — bump along with devenv image upgrades). Most `make` targets are defined there.

## Common Commands

(See `common.mk` after `make update-common` for the full list.)

- `make build` / `make rebuild` — build (or no-cache rebuild) the devenv image
- `make bash` — interactive shell in the devenv container
- `make synth` / `make synth-to-file` — synthesize CFN; writes `dist/template.yaml` for the `-to-file` variant
- `make diff` — diff against deployed stack
- `make lint`
- `make test-unit` — CDK unit tests (`cdk/tests/unit`)
- `make deploy` / `make destroy` — single dev stack via the hardcoded params in this repo's `Makefile`
- `make test-main` — taskcat run (see `test/main-test/.taskcat.yml`)
- `make ami-ec2-build TEMPLATE_VERSION=<v>` — build AMI under the current `AWS_PROFILE`
- `make ami-docker-bash` — shell inside the packer container
- `make publish TEMPLATE_VERSION=<v>` / `make publish-diagram TEMPLATE_VERSION=<v>` — push CFN template / diagram to S3 (`oe-patterns-dev` profile)
- `make marketplace-validate` / `make marketplace-submit` / `make marketplace-status` — Catalog API workflow (`oe-patterns-prod` profile)
- `make clean-snapshots-tcat` / `make clean-logs-tcat` / `make clean-buckets-tcat` — taskcat cleanup

## Architecture

### CDK stack

`cdk/blueskypds/blueskypds_stack.py` composes the following common-library constructs (from `oe-patterns-cdk-common`):

- `Vpc` — bring-your-own or stack-created VPC
- `Dns` — Route53 hosted-zone integration; `add_alb(alb, add_wildcard=True)` provisions both the apex and a wildcard record (handles need wildcard subdomain resolution under the PDS hostname)
- `NotificationTopic` — SNS topic for stack notifications
- `Ses` — SES domain identity + Easy DKIM, with a Lambda that writes the SMTP password into the instance secret
- `Asg` — singleton EC2 ASG with persistent data volume
- `Alb` — ALB with ACM cert, target group health check `/xrpc/_health`

The `Asg` is wired with an extra IAM policy (`AllowUpdateInstanceSecret`) so the instance's first-boot script can extend the secret with PDS-generated keys. It also `add_dependency(ses.generate_smtp_password_custom_resource)` so the SES Lambda has finished writing the SMTP password before the instance boots and reads it.

### AMI build

`packer/ami.json` (source: latest official `debian-13-arm64-*` AMI, owner `136693071363`, root device `/dev/xvda`) + `packer/debian_13_appinstall.sh`. The install script:

1. Runs the shared preinstall (`debian_13_preinstall.sh` from `aws-marketplace-utilities` at `SCRIPT_VERSION`) with `--use-graviton`.
2. Installs Docker CE (from Docker's official Debian apt repo), nginx, php-fpm, sqlite3.
3. Drops the `.well-known/atproto-did` PHP handler.
4. Downloads `pdsadmin` for `v$PDS_VERSION` (deprecated upstream; kept for compatibility).
5. Bakes `/root/check-secrets.py` (the lazy-secret-fill script) and the `pds.service` systemd unit.
6. Pre-pulls `ghcr.io/bluesky-social/pds:$PDS_VERSION`.
7. Runs the shared postinstall (`debian_13_postinstall.sh`).

The hardcoded `AMI_ID` constant (with the AMI name in its comment) near the top of `cdk/blueskypds/blueskypds_stack.py` is updated after every build.

### User data

`cdk/blueskypds/user_data.sh` runs at instance boot (templated via CFN `${...}` substitution). It:

- Configures the CloudWatch agent (system + nginx logs split between `AsgSystemLogGroup` and `AsgAppLogGroup`).
- Generates the self-signed cert at `/etc/ssl/{certs,private}/nginx-selfsigned.{crt,key}`.
- Writes the nginx site config that proxies `/` → `localhost:3000` and routes `/.well-known/atproto-did` to PHP.
- Calls `/root/check-secrets.py` to lazy-fill PDS keys into the instance secret.
- Reads the secret via SSM (`/aws/reference/secretsmanager/${InstanceSecretName}`) into `/opt/oe/patterns/instance.json`, URL-encodes the SMTP password, and writes `/data/pds/pds.env`. Both files hold secrets and are written root-only (mode 600, under `umask 077`).
- Appends the runtime restart/awslogs/ports/volume block to the AMI-baked `compose.yaml` (the AMI version only has `services.pds.image`; user-data adds the rest so awslogs picks up the per-stack log group).
- Waits (up to 600 s) for `/xrpc/_health` to return 200 on `127.0.0.1:3000` and through nginx on `https://127.0.0.1/`, then `cfn-signal`s success; a failed `systemctl restart pds` or the timeout signals `--exit-code 1`. Unit tests run this tail of the script with stubbed commands.

## Versioning conventions

- **Pattern version** — set by git tag (`1.0.0`, etc.) and `git describe`. CDK reads it via `TEMPLATE_VERSION` env var or `git describe`.
- **PDS version** — `PDS_VERSION` in `packer/debian_13_appinstall.sh`.
- **Common-library** — pinned in `cdk/requirements.txt` (`oe-patterns-cdk-common@<tag>`). This pattern uses the **plain `requirements.txt`** convention (no `setup.py` / `-e .`).

## Dependencies

`cdk/requirements.txt`:
- `aws-cdk-lib==2.225.0`
- `constructs>=10.0.0,<11.0.0`
- `oe-patterns-cdk-common@4.11.0`

`Dockerfile` base: `ordinaryexperts/aws-marketplace-patterns-devenv:2.8.7`. Shared provisioning scripts: `SCRIPT_VERSION=1.15.0`.

## Files to update when releasing

1. `packer/debian_13_appinstall.sh` — `PDS_VERSION`
2. `cdk/blueskypds/blueskypds_stack.py` — `AMI_ID` and `NEXT_RELEASE_PREFIX` (`v<version>`, dots stripped)
3. `Makefile` `deploy` target — `AsgAmiIdv<version>=<ami>`
4. `cdk/requirements.txt` — common-library / cdk-lib bumps
5. `Dockerfile` — devenv image
6. `CHANGELOG.md`
7. `marketplace_config.yaml` — `architecture_diagram_url` version
   - `test/integration/config.yaml` — `expected_version` (the PDS version)
8. Git tag

Unit tests: `make test-unit` (`cdk/tests/unit`).

## Git workflow

- Default branches: `main`, `develop`.
- Releases follow git-flow: `feature/* → develop → release/X.Y.Z → main + tag`. Commit and release permissions are set in the parent folder's `CLAUDE.md`.
- **Don't add commands to `common.mk`** — that file is managed in `aws-marketplace-utilities`.

## Known gaps in this repo

- `test/integration/` covers health, `describeServer`, the `.well-known/atproto-did` handler and TLS, but not account creation or posting (those need writes to the public PLC directory).
- cdk-common's `Asg` defaults `root_volume_device_name` to `/dev/sda1`; this pattern doesn't set `root_volume_size`, so the Debian AMI's `/dev/xvda` root is used as-is. Set `root_volume_device_name="/dev/xvda"` if a root volume size is ever added.
