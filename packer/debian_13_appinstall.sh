#!/bin/bash -eux
# Packer's execute_command invokes this as `bash <path>`, which makes the
# shebang's flags a no-op. Re-enable errexit/nounset/xtrace explicitly so
# provisioning failures abort the build instead of silently shipping a
# broken AMI.
set -eux

# aws-marketplace-utilities release with the shared pre/postinstall scripts
SCRIPT_VERSION=1.13.0
SCRIPT_PREINSTALL=debian_13_preinstall.sh
SCRIPT_POSTINSTALL=debian_13_postinstall.sh

# preinstall steps
curl -fO --retry 5 --retry-all-errors "https://raw.githubusercontent.com/ordinaryexperts/aws-marketplace-utilities/$SCRIPT_VERSION/packer_provisioning_scripts/$SCRIPT_PREINSTALL"
chmod +x "$SCRIPT_PREINSTALL"
./"$SCRIPT_PREINSTALL" --use-graviton
rm "$SCRIPT_PREINSTALL"

#
# Bluesky PDS
#  * https://github.com/bluesky-social/pds?tab=readme-ov-file#self-hosting-pds
#

PDS_VERSION=0.4.7001

export DEBIAN_FRONTEND=noninteractive

# prereqs (xxd and openssl: check-secrets.py generates the PLC rotation key)
apt-get -y install curl wget gnupg ca-certificates openssl sqlite3 xxd python3-boto3

# Docker Engine from Docker's official Debian apt repository
# https://docs.docker.com/engine/install/debian/#install-using-the-repository
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc
cat <<DOCKER_SOURCES > /etc/apt/sources.list.d/docker.sources
Types: deb
URIs: https://download.docker.com/linux/debian
Suites: $(. /etc/os-release && echo "$VERSION_CODENAME")
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
DOCKER_SOURCES
apt-get update
# No Recommends: they pull in docker-ce-rootless-extras (unused here) and enlarge
# the AMI's vulnerability-scan surface. apparmor is installed explicitly because
# Debian's kernel enables AppArmor and dockerd needs apparmor_parser to load its
# docker-default profile.
apt-get -y install --no-install-recommends apparmor docker-ce docker-ce-cli containerd.io docker-compose-plugin
mkdir -p /etc/docker
cat <<DOCKERD_CONFIG >/etc/docker/daemon.json
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "500m",
    "max-file": "4"
  }
}
DOCKERD_CONFIG

if [ ! "${IN_DOCKER:-}" = true ]; then
    systemctl enable docker
    systemctl restart docker
fi
docker compose version

# nginx + PHP-FPM serve /.well-known/atproto-did. Install php-fpm, not the `php`
# metapackage, which would pull in Apache. nginx talks to the version-neutral
# /run/php/php-fpm.sock, which Debian's php-fpm unit links to the versioned socket.
apt-get -y install nginx php-fpm php-curl
PHP_VER=$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')
test -f "/etc/php/$PHP_VER/fpm/pool.d/www.conf"
# allow php to run the atproto-did script
echo 'security.limit_extensions = .php .php3 .php4 .php5 .php7 atproto-did' >> "/etc/php/$PHP_VER/fpm/pool.d/www.conf"
mkdir -p /var/www/html/.well-known
cat <<'EOF' > /var/www/html/.well-known/atproto-did
<?php
// Get the domain (handle) from the HTTP Host header
$handle = $_SERVER['HTTP_HOST'];

// Define the API endpoint (localhost)
$api_url = "https://localhost/xrpc/com.atproto.identity.resolveHandle?handle=" . urlencode($handle);

// Use cURL to query the API
$ch = curl_init();
curl_setopt($ch, CURLOPT_URL, $api_url);
curl_setopt($ch, CURLOPT_RETURNTRANSFER, true);
curl_setopt($ch, CURLOPT_SSL_VERIFYHOST, 0); // Disable host verification for self-signed cert
curl_setopt($ch, CURLOPT_SSL_VERIFYPEER, false); // Disable peer verification for self-signed cert

$response = curl_exec($ch);
$http_code = curl_getinfo($ch, CURLINFO_HTTP_CODE);

curl_close($ch);

// Check if the API returned a successful response
if ($http_code === 200) {
    $data = json_decode($response, true);
    if (isset($data['did'])) {
        // Return the DID as plain text
        header("Content-Type: text/plain");
        echo $data['did'];
        exit;
    }
}

// If the handle is not found or an error occurs, return 404
http_response_code(404);
echo "Not Found";
?>
EOF

# remove default site
rm -f /etc/nginx/sites-enabled/default

# pdsadmin is deprecated upstream (use `docker exec pds goat pds admin ...`); it is
# kept for compatibility with existing runbooks. Its subcommands are fetched from
# upstream's main branch at run time.
curl --silent --show-error --fail --retry 5 --retry-all-errors \
     --output "/usr/local/bin/pdsadmin" \
     "https://raw.githubusercontent.com/bluesky-social/pds/refs/tags/v$PDS_VERSION/pdsadmin.sh"
chmod +x /usr/local/bin/pdsadmin

# the instance secret is written here at boot: root-only
mkdir -p /opt/oe/patterns
chmod 700 /opt/oe/patterns

cat <<EOF > /root/check-secrets.py
#!/usr/bin/env python3

import boto3
import json
import subprocess
import sys

region_name = sys.argv[1]
secret_name = sys.argv[2]

client = boto3.client("secretsmanager", region_name=region_name)
response = client.list_secrets(
  Filters=[{"Key": "name", "Values": [secret_name]}]
)
arn = response["SecretList"][0]["ARN"]
response = client.get_secret_value(
  SecretId=arn
)
current_secret = json.loads(response["SecretString"])
needs_update = False
if not 'pds_jwt_secret' in current_secret:
  needs_update = True
  cmd = 'openssl rand --hex 16'
  output = subprocess.run(cmd, stdout=subprocess.PIPE, shell=True).stdout.decode('utf-8').strip()
  current_secret['pds_jwt_secret'] = output
if not 'pds_admin_password' in current_secret:
  needs_update = True
  cmd = 'openssl rand --hex 16'
  output = subprocess.run(cmd, stdout=subprocess.PIPE, shell=True).stdout.decode('utf-8').strip()
  current_secret['pds_admin_password'] = output
if not 'pds_plc_rotation_key_k256_private_key_hex' in current_secret:
  needs_update = True
  cmd = 'openssl ecparam --name secp256k1 --genkey --noout --outform DER | tail --bytes=+8 | head --bytes=32 | xxd --plain --cols 32'
  output = subprocess.run(cmd, stdout=subprocess.PIPE, shell=True).stdout.decode('utf-8').strip()
  current_secret['pds_plc_rotation_key_k256_private_key_hex'] = output
if needs_update:
  client.update_secret(
    SecretId=arn,
    SecretString=json.dumps(current_secret)
  )
else:
  print('Secrets already generated - no action needed.')
EOF
chown root:root /root/check-secrets.py
chmod 744 /root/check-secrets.py

cat <<SYSTEMD_UNIT_FILE >/etc/systemd/system/pds.service
[Unit]
Description=Bluesky PDS Service
Documentation=https://github.com/bluesky-social/pds
Requires=docker.service
After=docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
WorkingDirectory=/pds
ExecStart=/usr/bin/docker compose --file /root/compose.yaml up --detach
ExecStop=/usr/bin/docker compose --file /root/compose.yaml down

[Install]
WantedBy=default.target
SYSTEMD_UNIT_FILE

systemctl daemon-reload

# pull the image
cat <<EOF > /root/compose.yaml
services:
  pds:
    container_name: pds
    image: ghcr.io/bluesky-social/pds:$PDS_VERSION
EOF
if [ ! "${IN_DOCKER:-}" = true ]; then
    docker compose --file /root/compose.yaml pull
fi

# post install steps
curl -fO --retry 5 --retry-all-errors "https://raw.githubusercontent.com/ordinaryexperts/aws-marketplace-utilities/$SCRIPT_VERSION/packer_provisioning_scripts/$SCRIPT_POSTINSTALL"
chmod +x "$SCRIPT_POSTINSTALL"
./"$SCRIPT_POSTINSTALL"
rm "$SCRIPT_POSTINSTALL"
