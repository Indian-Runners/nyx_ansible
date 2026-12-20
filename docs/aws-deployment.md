# Step-by-step AWS deployment

This guide provides copy-paste commands to create an Ubuntu instance on AWS,
deploy NYX with Ansible, verify the result, update it, and delete the instance.
Run the commands from a macOS/Linux terminal at the root of the `nyx-ansible`
repository.

## Prerequisites

- AWS CLI installed and configured: `aws sts get-caller-identity` must answer.
- An existing EC2 key pair and its local private key file (e.g. `~/.ssh/my-key.pem`).
- A Security Group allowing ports **22**, **80** and **443**.
- Python 3 and `git`.

## Step 1 — Open the repository directory

```bash
cd nyx-ansible
```

## Step 2 — Set the variables

Adjust these values to your AWS account (region, key pair, Security Group, subnet).

```bash
export AWS_REGION="eu-central-1"
export INSTANCE_NAME="nyx-ubuntu-8gb"
export INSTANCE_TYPE="t3.large"          # 2 vCPU / 8 GB RAM
export VOLUME_SIZE="60"                  # GB
export KEY_NAME="my-key"
export KEY_FILE="$HOME/.ssh/my-key.pem"
export SECURITY_GROUP_ID="sg-0123456789abcdef0"
export SUBNET_ID="subnet-0123456789abcdef0"
```

To find your AWS identifiers:

```bash
aws ec2 describe-key-pairs --region "$AWS_REGION" \
  --query 'KeyPairs[].KeyName' --output table

aws ec2 describe-security-groups --region "$AWS_REGION" \
  --query 'SecurityGroups[].{ID:GroupId,Name:GroupName}' --output table

aws ec2 describe-subnets --region "$AWS_REGION" \
  --query 'Subnets[].{ID:SubnetId,AZ:AvailabilityZone,Public:MapPublicIpOnLaunch}' \
  --output table
```

## Step 3 — Find the latest Ubuntu 24.04 AMI

```bash
export AMI_ID=$(aws ec2 describe-images \
  --region "$AWS_REGION" \
  --owners 099720109477 \
  --filters 'Name=name,Values=ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*' \
            'Name=state,Values=available' \
  --query 'reverse(sort_by(Images, &CreationDate))[0].ImageId' \
  --output text)
echo "$AMI_ID"
```

## Step 4 — Create the instance

```bash
export INSTANCE_ID=$(aws ec2 run-instances \
  --region "$AWS_REGION" \
  --image-id "$AMI_ID" \
  --instance-type "$INSTANCE_TYPE" \
  --key-name "$KEY_NAME" \
  --security-group-ids "$SECURITY_GROUP_ID" \
  --subnet-id "$SUBNET_ID" \
  --associate-public-ip-address \
  --count 1 \
  --block-device-mappings "DeviceName=/dev/sda1,Ebs={VolumeSize=${VOLUME_SIZE},VolumeType=gp3,DeleteOnTermination=true,Encrypted=true}" \
  --metadata-options 'HttpTokens=required,HttpPutResponseHopLimit=2,HttpEndpoint=enabled' \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${INSTANCE_NAME}}]" \
                       "ResourceType=volume,Tags=[{Key=Name,Value=${INSTANCE_NAME}}]" \
  --query 'Instances[0].InstanceId' --output text)
echo "$INSTANCE_ID"
```

## Step 5 — Wait for boot and get the public IP

```bash
aws ec2 wait instance-running --region "$AWS_REGION" --instance-ids "$INSTANCE_ID"
aws ec2 wait instance-status-ok --region "$AWS_REGION" --instance-ids "$INSTANCE_ID"

export PUBLIC_IP=$(aws ec2 describe-instances \
  --region "$AWS_REGION" \
  --instance-ids "$INSTANCE_ID" \
  --query 'Reservations[0].Instances[0].PublicIpAddress' \
  --output text)
echo "$PUBLIC_IP"

chmod 600 "$KEY_FILE"
ssh -i "$KEY_FILE" -o StrictHostKeyChecking=accept-new "ubuntu@${PUBLIC_IP}" \
  'hostname; . /etc/os-release && echo "$PRETTY_NAME"; free -h | head -2'
```

## Step 6 — Install Ansible in a local virtual environment

```bash
python3 -m venv .venv
source .venv/bin/activate
python -m pip install --upgrade pip
pip install 'ansible-core>=2.17,<2.20'
ansible-galaxy collection install -r requirements.yml
```

In every new terminal, activate the environment again:

```bash
source .venv/bin/activate
ansible-playbook --version
```

## Step 7 — Create the local inventory

This writes `inventory/prod.local.yml` (ignored by git) with the new instance IP
and the profile suited to an 8 GB RAM / 60 GB disk machine.

```bash
cat > inventory/prod.local.yml <<EOF
---
all:
  children:
    nyx:
      hosts:
        nyx_aws:
          ansible_host: ${PUBLIC_IP}
          ansible_user: ubuntu
          ansible_ssh_private_key_file: ${KEY_FILE}

          nyx_domain: ${PUBLIC_IP}
          nyx_tls_mode: selfsigned
          nyx_tls_email: admin@example.org

          nyx_es_nodes:
            - name: elasticsearch
              hostname: SingleNode
              node_name: MainNode
              roles: '["master", "data", "ingest"]'
              heap: 1g
              memory: 1536M

          nyx_manage_ufw: true
          nyx_manage_swap: true

          nyx_modules:
            kibana: true
            kibananyx: true
            grafana: true
            grafananyx: true
            nodered: true
            kaoto: true
            cerebro: false
            jupylab: true
            logs: true
            controls: false
            prometheus: true
            monitor_docker: true
            jasper: true
            converter: true
            ssh_attacks: false
            redis_commander: false

          nyx_verify_min_containers: 20
EOF
```

If you already have an `inventory/prod.local.yml`, do not overwrite it: only
update `ansible_host` and `nyx_domain` with `${PUBLIC_IP}`.

## Step 8 — Validate before deploying

```bash
ansible-inventory -i inventory/prod.local.yml --graph
ansible-playbook playbooks/site.yml -i inventory/prod.local.yml --syntax-check
ansible-playbook tests/render-compose.yml
```

## Step 9 — Deploy NYX

```bash
ansible-playbook playbooks/site.yml -i inventory/prod.local.yml
```

The first deployment usually takes 15 to 20 minutes (Docker installation,
image downloads, stack startup and index initialization). With a self-signed
certificate, the browser TLS warning is expected.

## Step 10 — Verify the deployment

```bash
ansible-playbook playbooks/verify.yml -i inventory/prod.local.yml

curl -sk "https://${PUBLIC_IP}/api/v1/config"; echo
curl -sk -o /dev/null -w 'UI HTTP %{http_code}\n' "https://${PUBLIC_IP}/"

ssh -i "$KEY_FILE" "ubuntu@${PUBLIC_IP}" \
  'docker ps --format "{{.Names}}" | sort'
```

Expected result: the mandatory services are running, the API answers with
`"status": "ok"`, the UI answers `200`, and the stack runs about thirty
containers.

## Step 11 — Retrieve the administrator password

```bash
ssh -i "$KEY_FILE" "ubuntu@${PUBLIC_IP}" \
  "sudo grep '^admin_password:' /data/nyx/.nyx-secrets.yml"
```

Then open `https://${PUBLIC_IP}` in your browser with:
- username: `admin`
- password: the value printed by the command

## Step 12 — Update an existing instance

To apply a new image version or a configuration change without reinstalling
everything:

```bash
source .venv/bin/activate
ansible-playbook playbooks/deploy.yml -i inventory/prod.local.yml
```

To re-apply the full configuration (idempotent):

```bash
ansible-playbook playbooks/site.yml -i inventory/prod.local.yml
```

## Step 13 — Delete the instance

```bash
aws ec2 terminate-instances --region "$AWS_REGION" --instance-ids "$INSTANCE_ID"
aws ec2 wait instance-terminated --region "$AWS_REGION" --instance-ids "$INSTANCE_ID"
```

The EBS volume created by this guide is deleted automatically with the instance.
