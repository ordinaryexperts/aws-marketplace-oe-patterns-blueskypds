import json
import pathlib
import re

import aws_cdk as core
import aws_cdk.assertions as assertions
from aws_cdk.assertions import Match

from blueskypds.blueskypds_stack import BlueskypdsStack, NEXT_RELEASE_PREFIX

REPO = pathlib.Path(__file__).resolve().parents[3]


def synth():
    app = core.App()
    stack = BlueskypdsStack(app, "blueskypds")
    return assertions.Template.from_stack(stack)


def user_data(t):
    # Fn::Base64 { Fn::Sub [ <script>, <vars> ] }
    lts = t.find_resources("AWS::EC2::LaunchTemplate")
    assert len(lts) == 1
    lt = next(iter(lts.values()))
    return lt["Properties"]["LaunchTemplateData"]["UserData"]["Fn::Base64"]["Fn::Sub"][0]


def test_versioned_ami_parameter():
    t = synth()
    assert NEXT_RELEASE_PREFIX == "v230"
    params = t.to_json()["Parameters"]
    assert "AsgAmiIdv230" in params
    assert "AsgAmiIdv220" not in params


def test_singleton_asg_with_data_volume_and_wildcard_dns():
    t = synth()
    t.has_resource_properties("AWS::AutoScaling::AutoScalingGroup", Match.object_like({
        "MaxSize": "1",
        "MinSize": "1",
    }))
    t.resource_count_is("AWS::EC2::Volume", 1)
    t.has_resource("AWS::EC2::Volume", {"DeletionPolicy": "Snapshot", "UpdateReplacePolicy": "Snapshot"})
    # handles resolve as <handle>.<hostname>, so the wildcard record is required
    groups = t.find_resources("AWS::Route53::RecordSetGroup")
    assert "DnsSubdomainRecordSetGroup" in groups, list(groups)
    names = json.dumps(groups["DnsSubdomainRecordSetGroup"]["Properties"]["RecordSets"])
    assert "*." in names, names


def test_alb_health_check_path():
    t = synth()
    t.has_resource_properties("AWS::ElasticLoadBalancingV2::TargetGroup", Match.object_like({
        "HealthCheckPath": "/xrpc/_health",
    }))


def test_system_log_group_retention_90_days():
    # cdk-common 4.9.0+: boot/OS logs kept 90 days, app logs 2 years
    t = synth()
    t.has_resource_properties("AWS::Logs::LogGroup", {"RetentionInDays": 90})
    t.has_resource_properties("AWS::Logs::LogGroup", {"RetentionInDays": 731})


def test_user_data_uses_version_neutral_php_fpm_socket():
    # Debian 13 ships PHP 8.4; the AMI's PHP version must not be hard-coded
    ud = user_data(synth())
    assert "fastcgi_pass unix:/run/php/php-fpm.sock;" in ud
    assert "php8.3" not in ud


def test_user_data_writes_secrets_root_only():
    ud = user_data(synth())
    get_secret = ud.index("aws ssm get-parameter")
    assert ud.rindex("umask 077", 0, get_secret) < get_secret
    assert "chmod 600 /opt/oe/patterns/instance.json" in ud
    pds_env = ud.index('cat <<PDS_CONFIG >"/data/pds/pds.env"')
    assert ud.rindex("umask 077", 0, pds_env) > get_secret
    assert "chmod 600 /data/pds/pds.env" in ud
    assert "set -x" not in ud


def test_user_data_makes_no_external_calls():
    # Marketplace rejects user data that reaches external endpoints at boot.
    # Only IMDS (http://169.254.169.254) and AWS APIs are allowed; the PDS
    # notifies its relays (PDS_CRAWLERS) itself once it runs.
    ud = user_data(synth())
    assert "request-crawl" not in ud
    assert "curl https://" not in ud
    assert not re.search(r"curl[^\n]*https://", ud)
    for cmd in ("wget ", "docker pull", "pip install", "git clone", "apt-get", "apt install"):
        assert cmd not in ud, cmd
    for url in re.findall(r"curl[^\n]*?(https?://[^\s\"']+)", ud):
        assert url.startswith("http://169.254.169.254/"), url


def test_compose_never_pulls_at_boot():
    ud = user_data(synth())
    assert "pull_policy: never" in ud


def test_crawlers_follow_request_crawl_parameter():
    ud = user_data(synth())
    assert 'if [[ "${RequestCrawlFromBluesky}" == "true" ]]; then\n    PDS_CRAWLERS="https://bsky.network"' in ud
    assert 'PDS_CRAWLERS="$PDS_CRAWLERS"' in ud


def test_first_use_instructions_use_goat():
    t = synth()
    out = t.to_json()["Outputs"]["FirstUseInstructions"]["Value"]
    assert "docker exec pds goat pds admin account create" in out
    assert "docker exec pds goat relay host request-crawl <hostname>" in out
    assert "pdsadmin" not in out


def test_packer_targets_debian_13_arm64():
    ami = json.loads((REPO / "packer" / "ami.json").read_text())
    b = ami["builders"][0]
    assert b["source_ami_filter"]["owners"] == ["136693071363"]
    assert b["source_ami_filter"]["filters"]["name"] == "debian-13-arm64-*"
    assert b["ssh_username"] == "admin"
    assert [m["device_name"] for m in b["launch_block_device_mappings"]] == ["/dev/xvda"]
    assert b["instance_type"].startswith(("m7g", "t4g", "c7g", "m8g"))
    assert ami["provisioners"][0]["script"] == "./packer/debian_13_appinstall.sh"


def test_appinstall_versions_and_docker_repo():
    s = (REPO / "packer" / "debian_13_appinstall.sh").read_text()
    assert "\nPDS_VERSION=0.4.7001\n" in s
    assert "\nSCRIPT_VERSION=1.13.0\n" in s
    assert "SCRIPT_PREINSTALL=debian_13_preinstall.sh" in s
    assert "SCRIPT_POSTINSTALL=debian_13_postinstall.sh" in s
    assert "--use-graviton" in s
    assert "https://download.docker.com/linux/debian" in s
    assert "linux/ubuntu" not in s
    assert "/etc/php/8.3" not in s
    assert "\nset -eux\n" in s
