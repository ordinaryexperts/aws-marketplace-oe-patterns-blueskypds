# Unreleased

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
