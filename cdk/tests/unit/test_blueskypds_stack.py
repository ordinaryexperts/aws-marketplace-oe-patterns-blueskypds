import json
import os
import pathlib
import re
import subprocess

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
    # Only IMDS (http://169.254.169.254), the instance's own loopback (the
    # readiness check) and AWS APIs are allowed; the PDS notifies its relays
    # (PDS_CRAWLERS) itself once it runs.
    ud = user_data(synth())
    assert "request-crawl" not in ud
    assert "curl https://" not in ud
    for cmd in ("wget ", "docker pull", "pip install", "git clone", "apt-get", "apt install"):
        assert cmd not in ud, cmd
    urls = re.findall(r"curl[^\n]*?(https?://[^\s\"']+)", ud)
    assert urls
    for url in urls:
        assert url.startswith(("http://169.254.169.254/", "http://127.0.0.1:", "https://127.0.0.1/")), url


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


# --- readiness gate before cfn-signal -------------------------------------
#
# The tail of the user data (from `systemctl enable pds` to `cfn-signal`) is
# run in bash with systemctl, curl, date, sleep and cfn-signal stubbed on PATH,
# so the exit code sent to CloudFormation is checked for each outcome.

STUBS = {
    "systemctl": """#!/bin/bash
if [ "$1" = restart ]; then exit "$STUB_RESTART_RC"; fi
exit 0
""",
    # :3000 is the container, anything else is nginx. The PDS answers
    # $STUB_PDS_CODE once it has been asked $STUB_PDS_AFTER times (000 before).
    "curl": """#!/bin/bash
for a in "$@"; do url="$a"; done
if [[ "$url" == *:3000/* ]]; then
    n=$(cat "$STUB_DIR/pds_calls" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$STUB_DIR/pds_calls"
    if [ "$n" -gt "$STUB_PDS_AFTER" ]; then printf '%s' "$STUB_PDS_CODE"; else printf '000'; fi
else
    printf '%s' "$STUB_NGINX_CODE"
fi
""",
    # a clock that moves 60s per call
    "date": """#!/bin/bash
t=$(cat "$STUB_DIR/clock" 2>/dev/null || echo 1000000); t=$((t + 60)); echo "$t" > "$STUB_DIR/clock"
echo "$t"
""",
    "sleep": "#!/bin/bash\nexit 0\n",
    "cfn-signal": "#!/bin/bash\necho \"$@\" > \"$STUB_DIR/signal\"\n",
}


def readiness_tail():
    ud = user_data(synth())
    tail = ud[ud.index("systemctl enable pds"):]
    tail = (tail.replace("${AWS::StackName}", "teststack")
            .replace("${AWS::Region}", "us-east-1")
            .replace("${AsgReprovisionString}", "x"))
    assert "${" not in tail, tail
    return tail


def run_readiness(tmp_path, restart_rc=0, pds_code="200", pds_after=0, nginx_code="200"):
    bindir = tmp_path / "bin"
    bindir.mkdir()
    for name, body in STUBS.items():
        f = bindir / name
        f.write_text(body)
        f.chmod(0o755)
    script = tmp_path / "tail.sh"
    script.write_text("#!/bin/bash\n" + readiness_tail())
    env = dict(os.environ,
               PATH=f"{bindir}:{os.environ['PATH']}",
               STUB_DIR=str(tmp_path),
               STUB_RESTART_RC=str(restart_rc),
               STUB_PDS_CODE=pds_code,
               STUB_PDS_AFTER=str(pds_after),
               STUB_NGINX_CODE=nginx_code)
    subprocess.run(["bash", str(script)], env=env, check=True, timeout=60,
                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    signal = (tmp_path / "signal").read_text().split()
    assert signal[signal.index("--resource") + 1] == "Asg"
    assert signal[signal.index("--stack") + 1] == "teststack"
    calls = int((tmp_path / "pds_calls").read_text()) if (tmp_path / "pds_calls").exists() else 0
    return signal[signal.index("--exit-code") + 1], calls


def test_signal_success_once_pds_answers(tmp_path):
    code, calls = run_readiness(tmp_path, pds_after=3)
    assert code == "0"
    assert calls == 4  # kept polling while the PDS refused connections


def test_signal_failure_when_restart_fails(tmp_path):
    code, calls = run_readiness(tmp_path, restart_rc=1)
    assert code == "1"
    assert calls == 0


def test_signal_failure_when_pds_never_answers(tmp_path):
    code, calls = run_readiness(tmp_path, pds_after=10**6)
    assert code == "1"
    assert 1 <= calls <= 12  # gave up at the deadline


def test_signal_failure_when_pds_unhealthy(tmp_path):
    code, _ = run_readiness(tmp_path, pds_code="503", pds_after=0)
    assert code == "1"


def test_signal_failure_when_nginx_not_serving(tmp_path):
    # the ALB checks through nginx; a PDS that answers on :3000 is not enough
    code, _ = run_readiness(tmp_path, nginx_code="502")
    assert code == "1"


def test_health_wait_fits_signal_timeout():
    ud = user_data(synth())
    timeout = int(re.search(r"\nPDS_HEALTH_TIMEOUT=(\d+)\n", ud).group(1))
    t = synth().to_json()
    asg = next(r for r in t["Resources"].values() if r["Type"] == "AWS::AutoScaling::AutoScalingGroup")
    signal_timeout = asg["CreationPolicy"]["ResourceSignal"]["Timeout"]
    minutes = int(re.fullmatch(r"PT(\d+)M", signal_timeout).group(1))
    assert timeout < minutes * 60
