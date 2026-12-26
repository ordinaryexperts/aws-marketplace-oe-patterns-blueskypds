#!/bin/bash

# aws cloudwatch
cat <<'EOF' > /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json
{
  "agent": {
    "metrics_collection_interval": 60,
    "run_as_user": "root",
    "logfile": "/opt/aws/amazon-cloudwatch-agent/logs/amazon-cloudwatch-agent.log"
  },
  "metrics": {
    "metrics_collected": {
      "collectd": {
        "metrics_aggregation_interval": 60
      },
      "disk": {
        "drop_device": true,
        "measurement": ["used_percent"],
        "metrics_collection_interval": 60,
        "resources": ["*"]
      },
      "mem": {
        "measurement": ["mem_used_percent"],
        "metrics_collection_interval": 60
      }
    },
    "append_dimensions": {
      "AutoScalingGroupName": "${!aws:AutoScalingGroupName}"
    }
  },
  "logs": {
    "logs_collected": {
      "files": {
        "collect_list": [
          {
            "file_path": "/opt/aws/amazon-cloudwatch-agent/logs/amazon-cloudwatch-agent.log",
            "log_group_name": "${AsgSystemLogGroup}",
            "log_stream_name": "{instance_id}-/opt/aws/amazon-cloudwatch-agent/logs/amazon-cloudwatch-agent.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/dpkg.log",
            "log_group_name": "${AsgSystemLogGroup}",
            "log_stream_name": "{instance_id}-/var/log/dpkg.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/apt/history.log",
            "log_group_name": "${AsgSystemLogGroup}",
            "log_stream_name": "{instance_id}-/var/log/apt/history.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/cloud-init.log",
            "log_group_name": "${AsgSystemLogGroup}",
            "log_stream_name": "{instance_id}-/var/log/cloud-init.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/cloud-init-output.log",
            "log_group_name": "${AsgSystemLogGroup}",
            "log_stream_name": "{instance_id}-/var/log/cloud-init-output.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/auth.log",
            "log_group_name": "${AsgSystemLogGroup}",
            "log_stream_name": "{instance_id}-/var/log/auth.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/syslog",
            "log_group_name": "${AsgSystemLogGroup}",
            "log_stream_name": "{instance_id}-/var/log/syslog",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/amazon/ssm/amazon-ssm-agent.log",
            "log_group_name": "${AsgSystemLogGroup}",
            "log_stream_name": "{instance_id}-/var/log/amazon/ssm/amazon-ssm-agent.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/amazon/ssm/errors.log",
            "log_group_name": "${AsgSystemLogGroup}",
            "log_stream_name": "{instance_id}-/var/log/amazon/ssm/errors.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/nginx/access.log",
            "log_group_name": "${AsgAppLogGroup}",
            "log_stream_name": "{instance_id}-/var/log/nginx/access.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/nginx/error.log",
            "log_group_name": "${AsgAppLogGroup}",
            "log_stream_name": "{instance_id}-/var/log/nginx/error.log",
            "timezone": "UTC"
          }
        ]
      }
    },
    "log_stream_name": "{instance_id}"
  }
}
EOF
systemctl enable amazon-cloudwatch-agent
systemctl start amazon-cloudwatch-agent


# reprovision if access key is rotated
# access key serial: ${SesInstanceUserAccessKeySerial}

# reprovision if data volume size is changed
# asg data volume size: ${AsgDataVolumeSize}

openssl req -x509 -nodes -days 3650 -newkey rsa:2048 \
  -keyout /etc/ssl/private/nginx-selfsigned.key \
  -out /etc/ssl/certs/nginx-selfsigned.crt \
  -subj '/CN=localhost'

# setup nginx config
cat <<'EOF' > /etc/nginx/sites-enabled/blueskypds
server {
    listen 443 ssl;
    server_name ${Hostname};

    # SSL certificate configuration
    ssl_certificate /etc/ssl/certs/nginx-selfsigned.crt;
    ssl_certificate_key /etc/ssl/private/nginx-selfsigned.key;

    access_log /var/log/nginx/access.log;
    error_log /var/log/nginx/error.log;

    # Specific handler for `atproto-did` to treat it as a PHP file
    location = /.well-known/atproto-did {
        root /var/www/html;
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/run/php/php-fpm.sock;
        fastcgi_param SCRIPT_FILENAME $document_root/.well-known/atproto-did;
        include fastcgi_params;
    }

    location / {
        proxy_pass http://localhost:3000;
        proxy_set_header Host ${Hostname};
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "Upgrade";
    }
}
EOF
systemctl restart nginx

/root/check-secrets.py ${AWS::Region} ${InstanceSecretName}

# the instance secret and pds.env hold credentials: root-only (umask 077 around
# the writes; chmod also fixes files written by an earlier version)
mkdir -p /opt/oe/patterns
chmod 700 /opt/oe/patterns
OLD_UMASK=$(umask)
umask 077
aws ssm get-parameter \
    --name "/aws/reference/secretsmanager/${InstanceSecretName}" \
    --with-decryption \
    --query Parameter.Value \
| jq -r . > /opt/oe/patterns/instance.json
umask "$OLD_UMASK"
chmod 600 /opt/oe/patterns/instance.json

ACCESS_KEY_ID=$(cat /opt/oe/patterns/instance.json | jq -r .access_key_id)
# should be URL encoded...
SMTP_PASSWORD=$(cat /opt/oe/patterns/instance.json \
  | jq -r .smtp_password \
  | python3 -c 'import urllib.parse,sys; print(urllib.parse.quote(sys.stdin.read().strip(), safe=""))')
PDS_JWT_SECRET=$(cat /opt/oe/patterns/instance.json | jq -r .pds_jwt_secret)
PDS_ADMIN_PASSWORD=$(cat /opt/oe/patterns/instance.json | jq -r .pds_admin_password)
PDS_PLC_ROTATION_KEY_K256_PRIVATE_KEY_HEX=$(cat /opt/oe/patterns/instance.json | jq -r .pds_plc_rotation_key_k256_private_key_hex)

mkdir -p /data/pds
chmod 700 /data/pds
# symlink /pds to /data/pds
ln -sfn /data/pds /pds

umask 077
cat <<PDS_CONFIG >"/data/pds/pds.env"
PDS_HOSTNAME="${Hostname}"
PDS_JWT_SECRET="$PDS_JWT_SECRET"
PDS_ADMIN_PASSWORD="$PDS_ADMIN_PASSWORD"
PDS_PLC_ROTATION_KEY_K256_PRIVATE_KEY_HEX="$PDS_PLC_ROTATION_KEY_K256_PRIVATE_KEY_HEX"
PDS_DATA_DIRECTORY="/pds"
PDS_BLOBSTORE_DISK_LOCATION="/pds/blocks"
PDS_BLOB_UPLOAD_LIMIT=52428800
PDS_DID_PLC_URL="https://plc.directory"
PDS_BSKY_APP_VIEW_URL="https://api.bsky.app"
PDS_BSKY_APP_VIEW_DID="did:web:api.bsky.app"
PDS_REPORT_SERVICE_URL="https://mod.bsky.app"
PDS_REPORT_SERVICE_DID="did:plc:ar7c4by46qjdydhdevvrndac"
PDS_CRAWLERS="https://bsky.network"
PDS_EMAIL_SMTP_URL=smtp://$ACCESS_KEY_ID:$SMTP_PASSWORD@email-smtp.${AWS::Region}.amazonaws.com:587/
PDS_EMAIL_FROM_ADDRESS=no-reply@${Hostname}
LOG_ENABLED=true
PDS_CONFIG
umask "$OLD_UMASK"
chmod 600 /data/pds/pds.env

TOKEN=$(curl -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")
INSTANCE_ID=$(curl -H "X-aws-ec2-metadata-token: $TOKEN" -s http://169.254.169.254/latest/meta-data/instance-id)

# append the rest of the runtime config to the compose.yaml that was created in AMI
cat <<EOF >> /root/compose.yaml
    restart: unless-stopped
    logging:
      driver: awslogs
      options:
        awslogs-group: ${AsgAppLogGroup}
        awslogs-stream: $INSTANCE_ID-pds
    ports:
      - "3000:3000"
    volumes:
      - type: bind
        source: /data/pds
        target: /pds
    env_file:
      - /data/pds/pds.env
EOF

systemctl enable pds
systemctl restart pds
success=$?
cfn-signal --exit-code $success --stack ${AWS::StackName} --resource Asg --region ${AWS::Region}

# maybe request crawl based on value of RequestCrawlFromBluesky parameter
if [[ $success -eq 0 && "${RequestCrawlFromBluesky}" == "true" ]]
then
    # The relay checks this PDS at its public hostname, which only answers once
    # the DNS record resolves and the ALB target is healthy (5 checks, 30s apart).
    # A fixed sleep raced both, so wait for the PDS to answer there, then ask,
    # retrying: the relay's resolver may still cache an earlier "no such host".
    # goat ships in the PDS image (pdsadmin is deprecated upstream); its relay
    # defaults to https://bsky.network. Best effort: the PDS also notifies the
    # relays in PDS_CRAWLERS itself.
    CRAWL_REQUESTED=false
    for attempt in $(seq 1 40); do
        if curl -fsS -o /dev/null --max-time 10 "https://${Hostname}/xrpc/com.atproto.server.describeServer" \
            && docker exec pds goat relay host request-crawl ${Hostname}; then
            CRAWL_REQUESTED=true
            break
        fi
        sleep 30
    done
    if [[ "$CRAWL_REQUESTED" != "true" ]]; then
        echo "WARNING: the crawl request to bsky.network did not succeed; run 'sudo docker exec pds goat relay host request-crawl ${Hostname}' later"
    fi
fi
