-include common.mk

update-common:
	wget -O common.mk https://raw.githubusercontent.com/ordinaryexperts/aws-marketplace-utilities/1.10.3/common.mk

REBRAND_SCRIPT_VERSION = 1.10.0
REBRAND_SCRIPT_URL = https://raw.githubusercontent.com/ordinaryexperts/aws-marketplace-utilities/$(REBRAND_SCRIPT_VERSION)/scripts

fetch-reprice-script:
	mkdir -p scripts
	wget -q -O scripts/marketplace_reprice.py     $(REBRAND_SCRIPT_URL)/marketplace_reprice.py
	wget -q -O scripts/marketplace_reprice_lib.py $(REBRAND_SCRIPT_URL)/marketplace_reprice_lib.py

marketplace-reprice-dry-run: build fetch-reprice-script
	docker compose run -w /code --rm devenv \
	  bash -c "PYTHONPATH=/code/scripts python3 /code/scripts/marketplace_reprice.py --dry-run"

marketplace-reprice: build fetch-reprice-script
	docker compose run -w /code --rm devenv \
	  bash -c "PYTHONPATH=/code/scripts python3 /code/scripts/marketplace_reprice.py"

deploy: build
	docker compose run -w /code/cdk --rm devenv cdk deploy \
	--require-approval never \
	--parameters AlbCertificateArn=arn:aws:acm:us-east-1:992593896645:certificate/951d2b92-e609-4c1c-aaab-d3f07ef43971 \
	--parameters AlbIngressCidr=0.0.0.0/0 \
	--parameters AsgAmiIdv210=ami-084d5031be9bf8771 \
	--parameters AsgDataVolumeSize=102 \
	--parameters AsgReprovisionString=20241219.1 \
	--parameters AsgDiskUsageAlarmThreshold=75 \
	--parameters DnsHostname=blueskypds.dev.patterns.ordinaryexperts.com \
	--parameters DnsRoute53HostedZoneName=dev.patterns.ordinaryexperts.com \
	--parameters NotificationTopicEmail=dylan@ordinaryexperts.com \
	--parameters SesCreateDomainIdentity=false
