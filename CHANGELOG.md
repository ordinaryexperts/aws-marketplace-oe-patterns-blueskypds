# Unreleased

* Upgrade oe-patterns-cdk-common 4.11.0 -> 4.12.0. Deleting the stack now schedules the `<stack name>/instance/credentials` secret (SES SMTP credentials) for deletion with a 7-day recovery window; before, it was left behind. To keep it, restore it within 7 days with `aws secretsmanager restore-secret --secret-id <stack name>/instance/credentials`. Stack updates never delete it. No other resource changes.
* aws-marketplace-utilities provisioning scripts 1.15.0 -> 1.16.1: the AMI no longer contains qemu (`qemu-utils` and the `cloud-image-utils` / `cloud-utils` / `cloud-initramfs-growroot` packages that pulled it in). Root volume growth still works through cloud-init.
* devenv image 2.8.7 -> 2.8.9 (build and publish tooling only; no change to the deployed stack)
* `make update-common` fetches common.mk from aws-marketplace-utilities 1.16.1

# 2.3.1

* The instance now reports success to CloudFormation only once the PDS serves: `/xrpc/_health` must return 200 from the container and through nginx (the path the load balancer checks) within 10 minutes. Before, the signal was sent as soon as the container was started, so a stack create or update could complete while the PDS was still starting, and a PDS that never came up was reported as a success. A PDS that fails to start or doesn't answer in time now fails the create or update (and rolls back an update)
* The AMI is rebuilt with current Debian 13 package updates
* Shared provisioning scripts 1.13.0 -> 1.15.0 (no change to the AMI build steps)
* Bump versioned AMI parameter to `AsgAmiIdv231`

## Upgrade notes

* Updating the stack replaces the instance. The PDS data volume (SQLite databases, blobs, `pds.env`) is detached from the old instance and attached to the new one unchanged; accounts, posts and handles carry over
* In the stack-update wizard, set the new `AsgAmiIdv231` parameter (it replaces `AsgAmiIdv230`)

# 2.3.0

* Base image is now Debian 13 (trixie) instead of Ubuntu 24.04: Debian provides free security updates for its full package set, where Ubuntu LTS puts many fixes behind Ubuntu Pro
* The default SSH user is now `admin` (was `ubuntu`). Update any SSH scripts or key-pair access that log in as `ubuntu`; Session Manager access is unchanged
* Docker Engine is now installed from Docker's official Debian apt repository; PHP-FPM (for the `/.well-known/atproto-did` handle handler) is now PHP 8.4
* Upgrade Bluesky PDS from `0.4.5069` to `0.4.7001` (`@atproto/pds` 0.5.69 -> 0.7.1, goat 0.2.7 -> 0.2.11)
  * On first start the PDS runs a database migration (adds tables for permissioned spaces). No action is needed. The spaces preparation started by 2.2.0 now runs right away instead of being spread over up to 24 hours (upstream set `PDS_SPACES_MIGRATION_JITTER_WINDOW_MS=0`)
  * `pdsadmin` is deprecated upstream and will be removed in a future release. Use `goat`, which ships in the PDS container, e.g. `sudo docker exec pds goat pds admin account create --handle <handle> --email <email> --password <password>` or `sudo docker exec pds goat pds admin create-invites`. `pdsadmin` is still installed for now. The stack's first-use instructions now use `goat`
  * Invite codes remain required for sign-ups (unchanged). Upstream deprecated `PDS_INVITE_REQUIRED=false` (still honoured, with a startup warning) in favour of `PDS_UNSAFE_DISABLE_INVITE_CODES=true`, and supports disabling invites only for servers that aren't reachable from the internet
  * Hostnames of user-supplied URLs are now resolved with a DNS resolver instead of the system lookup; set `PDS_USE_SYSTEM_DNS_LOOKUP=true` to restore the old behaviour
* The boot script no longer requests a crawl from the Bluesky relay or makes any other connection outside AWS at boot. The PDS itself asks the relays in `PDS_CRAWLERS` to crawl it whenever its repos change (an account is created, a post is made), at most every 20 minutes, so a new PDS is announced with its first account. The `RequestCrawlFromBluesky` parameter now sets `PDS_CRAWLERS`: `true` (default) uses `https://bsky.network`; `false` leaves it empty, so the PDS is not announced to any relay (before, `false` only skipped the boot-time request and the PDS still notified bsky.network). To ask the relay again by hand: `sudo docker exec pds goat relay host request-crawl <hostname>`
* The PDS container is started with `pull_policy: never`: the image always comes from the AMI
* The instance secret file (`/opt/oe/patterns/instance.json`) and `/data/pds/pds.env` are now written root-only (mode 600)
* Upgrade oe-patterns-cdk-common 4.7.0 -> 4.11.0: the ASG system log group (boot and OS logs) now keeps events for 90 days instead of 2 years. On stack update CloudFormation changes the retention in place and CloudWatch then expires system log events older than 90 days. The application log group keeps 2 years
* Shared provisioning scripts 1.6.0 -> 1.13.0
* Bump versioned AMI parameter to `AsgAmiIdv230`

## Upgrade notes

* Updating the stack replaces the instance. The PDS data volume (SQLite databases, blobs, `pds.env`) is detached from the old instance and attached to the new one unchanged; accounts, posts and handles carry over
* In the stack-update wizard, set the new `AsgAmiIdv230` parameter (it replaces `AsgAmiIdv220`)

# 2.2.0

* Upgrade Bluesky PDS from `0.4.5009` to `0.4.5069`
  * Bundles Node 24.22.1 (June 2026 Node security releases) and goat 0.2.7
  * Adds permissioned "spaces". On first start, the PDS prepares existing accounts in the background: it updates local storage, creates an encryption (KEM) key per account, and publishes it to the account's DID document, spread over a randomized window of up to 24 hours. Progress shows in `/xrpc/_health` under `spacesMigration`. No action is needed; upstream's `PDS_SPACES_MIGRATION` setting (default `enabled`) can pause it if required.
  * Upstream raised the installer's sample `PDS_BLOB_UPLOAD_LIMIT` from 100 MB to 300 MB; this pattern's own default is unchanged
* Upgrade oe-patterns-cdk-common 4.5.2 -> 4.7.0 (no change to this stack's resources; this pattern has no Aurora database)
* devenv 2.8.3 -> 2.8.7
* Bump versioned AMI parameter to `AsgAmiIdv220`
* Flatten Marketplace pricing to $0.02/hr across all instance dimensions

# 2.1.0

* Upgrade Bluesky PDS from `0.4.219` to `0.4.5009` (latest upstream)
* Switch CloudFormation AMI parameter from `AsgAmiIdv200` to `AsgAmiIdv210` (versioned parameter convention) so stack updates surface AMI changes correctly

## Migration notes

* **Existing subscribers updating an in-place stack from 2.0.0 must update the parameter name** in their stack-update wizard from `AsgAmiIdv200` to `AsgAmiIdv210`. CloudFormation treats this as a real parameter change so the AMI swap is correctly applied.
* No data-format or upstream config breaking changes between PDS `0.4.219` and `0.4.5009` -- `pds.env` shape is unchanged and the SQLite + blob store on the EBS data volume are read by the new image as-is.

# 2.0.0

* Upgrade Bluesky PDS from `0.4.74` to `0.4.219` (latest upstream)
* Rebrand to **Bluesky PDS on AWS by FOSSonCloud** (README + Marketplace product metadata)
* Add `marketplace_config.yaml` for the AWS Marketplace Catalog API workflow (`plf_config.yaml` is deprecated)
* Bump devenv image `2.5.3 to 2.8.3` (Ubuntu 24.04 / Python 3.12 / PEP 668)
* Bump `aws-cdk-lib` `2.120.0 to 2.225.0`
* Bump `oe-patterns-cdk-common` `4.1.9 to 4.5.0`
* Switch CloudFormation AMI parameter from `AsgAmiId` to `AsgAmiIdv200` (versioned parameter convention) so stack updates surface AMI changes correctly
* `docker-compose.yml` now mounts `~/.aws` and forwards `AWS_PROFILE` (matches mastodon/discourse/open-webui)
* Add `test/integration/` smoke-test suite: `/xrpc/_health`, `com.atproto.server.describeServer`, `.well-known/atproto-did` PHP handler, SSL handshake, CloudFormation + EC2 sanity checks
* Drop the legacy `generated_ami_ids` regional map and `AWSAMIRegionMap` `CfnMapping` -- AWS Marketplace Catalog API now handles multi-region AMI replication automatically
* Drop stale `VpcId` / `VpcPrivateSubnet*Id` / `VpcPublicSubnet*Id` / `AsgDataVolumeSnapshot` from the Makefile `deploy` target (the IDs no longer exist; CDK creates a fresh VPC)
* Add `CLAUDE.md` documenting blueskypds-specific conventions

## Migration notes

* **Existing subscribers updating an in-place stack from 1.0.0 must update the parameter name** in their stack-update wizard from `AsgAmiId` to `AsgAmiIdv200`. CloudFormation treats this as a real parameter change so the AMI swap is correctly applied.
* No data-format or upstream config breaking changes between PDS `0.4.74` and `0.4.219` -- `pds.env` shape is unchanged and the SQLite + blob store on the EBS data volume are read by the new image as-is.

# 1.0.0

* Initial development
