# Bluesky PDS on AWS by FOSSonCloud

A FOSSonCloud AWS Marketplace Product

## Deploy with an AI agent

AI coding agents (Claude Code, Codex, Kiro, Cursor and others) can deploy this stack for you. Point your agent at the [deploy guide](https://fossoncloud.com/deploy/bluesky-pds/) ([Markdown](https://fossoncloud.com/deploy/bluesky-pds/index.md)), or install the [FOSSonCloud agent skill](https://github.com/ordinaryexperts/fossoncloud-agent-skills) and ask: "Install Bluesky PDS on AWS". The only step you do yourself is subscribing on AWS Marketplace.

## Overview

The [Bluesky PDS on AWS by FOSSonCloud Marketplace product](https://aws.amazon.com/marketplace/pp/prodview-i2neneoxrdcko) is a CloudFormation template with a custom AMI which provisions a production-ready [Bluesky PDS](https://github.com/bluesky-social/pds) system. It uses the following AWS services:

* VPC (operator can pass in VPC info or product can create a VPC)
* EC2 - it provisions an Auto Scaling Group for the web application tier
* ALB - load balancer for EC2 instance
* SES - for sending email
* Route53 - for setting up friendly domain names
* ACM - for SSL
* and others...(IAM, Secrets Manager, SSM)

## Architecture Diagram

![AWS Bluesky PDS Architecture Diagram](docs/aws-diagram.png)

## How to deploy

### Pre-work

Before deploying the pattern, you will need the following provisioned in the AWS account you are going to use:

* A hosted zone set up in Route53
* A SSL certificate set up in Amazon Certificate Manager

Also, this pattern optionally sets up a SES Domain Identity with EasyDKIM support based on the DNS Hosted Zone that is provided. If this SES Domain Identity already exists, you can set the `SesCreateDomainIdentity` parameter to `false`.

If you are just starting using SES with this product, then be aware your account will start in "sandbox" mode, and will only send emails to verified email identities. You will need to move to SES "production" mode before having general users in your site.

See [this AWS information about the SES sandbox](https://docs.aws.amazon.com/ses/latest/dg/request-production-access.html) for more info.

### Deploying

To deploy, subscribe to the product and then launch the provided CloudFormation template.

### Post-deploy setup

After an initial deployment, create the first user by connecting to the instance with SSM Session Manager and running `goat`, the admin CLI that ships in the PDS container. It reads the PDS admin password from the container's environment, so you don't need to look it up. The handle must end in your PDS hostname:

    $ sudo docker exec pds goat pds admin account create \
        --handle myhandle.pds.example.com \
        --email myemail@mydomain.com \
        --password 'choose-a-strong-password'

To let someone sign up from the Bluesky app instead, create an invite code and give it to them:

    $ sudo docker exec pds goat pds admin create-invites

Run `sudo docker exec pds goat pds admin --help` for the other commands (list accounts, take down, reset a password). See also:

https://github.com/bluesky-social/pds#creating-an-account

Invite codes are required for sign-ups. Don't disable them on an internet-facing PDS: open servers are targeted by spam sign-up scripts, and relays may throttle or block them.

`pdsadmin` is still installed for compatibility, but upstream deprecated it in PDS 0.4.7001 and will remove it.

The PDS asks the relays in `PDS_CRAWLERS` to crawl it whenever its repos change (at most every 20 minutes). To ask the Bluesky relay again by hand, for example after a long period without posts:

    $ sudo docker exec pds goat relay host request-crawl pds.example.com

### External connections

Bluesky PDS is a federated server. Once running, it:

- contacts the relays in `PDS_CRAWLERS` (`https://bsky.network` by default; empty when the `RequestCrawlFromBluesky` parameter is `false`) to ask them to crawl it;
- contacts the PLC directory (`https://plc.directory`) to create and update account DIDs;
- forwards app requests to the Bluesky AppView (`https://api.bsky.app`) and moderation reports to `https://mod.bsky.app`;
- sends email through Amazon SES;
- is fetched by other AT Protocol servers (relays, AppViews, other PDSes), which read the public repos and blobs of its accounts.

The instance does not download code at boot: the PDS image and all software come from the AMI. No customer data is sent to Ordinary Experts.

If you connect over SSH with an EC2 key pair, the SSH user is `admin` (Debian). Before 2.3.0 it was `ubuntu`.

