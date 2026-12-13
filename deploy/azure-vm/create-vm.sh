#!/usr/bin/env bash
# Creates the Azure VM that runs Chatwoot for chat.mie.ngo.
#
# Run it in Azure Cloud Shell (https://shell.azure.com, Bash), which is already
# signed in. It needs a subscription and a resource group to exist.
#
#   RESOURCE_GROUP=rg-chatwoot LOCATION=eastus ./create-vm.sh
#
# Optional: VM_NAME (default chatwoot-vm), VM_SIZE (default Standard_B2s:
# 2 vCPUs, 4 GB RAM), SUBSCRIPTION (default: Cloud Shell's current one),
# SSH_PUBLIC_KEY_FILE (default ~/.ssh/id_rsa.pub, created if missing).
set -euo pipefail

: "${RESOURCE_GROUP:?Set RESOURCE_GROUP, for example rg-chatwoot}"
: "${LOCATION:?Set LOCATION, for example eastus}"
VM_NAME="${VM_NAME:-chatwoot-vm}"
VM_SIZE="${VM_SIZE:-Standard_B2s}"
ADMIN_USER=azureuser
here="$(cd "$(dirname "$0")" && pwd)"

if [ -n "${SUBSCRIPTION:-}" ]; then
  az account set --subscription "$SUBSCRIPTION"
fi
echo "Subscription: $(az account show --query name -o tsv)"

key_file="${SSH_PUBLIC_KEY_FILE:-$HOME/.ssh/id_rsa.pub}"
if [ ! -f "$key_file" ]; then
  ssh-keygen -t rsa -b 4096 -N "" -f "${key_file%.pub}"
fi

az vm create \
  --resource-group "$RESOURCE_GROUP" \
  --location "$LOCATION" \
  --name "$VM_NAME" \
  --image Ubuntu2404 \
  --size "$VM_SIZE" \
  --os-disk-size-gb 64 \
  --admin-username "$ADMIN_USER" \
  --ssh-key-values "$key_file" \
  --public-ip-sku Standard \
  --public-ip-address-allocation static \
  --custom-data "$here/cloud-init.yaml" \
  --output none

# SSH (22) is opened by az vm create. Open HTTP for the certificate check and HTTPS.
az vm open-port --resource-group "$RESOURCE_GROUP" --name "$VM_NAME" --port 80,443 --priority 1010 --output none

ip="$(az vm show -d --resource-group "$RESOURCE_GROUP" --name "$VM_NAME" --query publicIps -o tsv)"
cat <<MSG

VM created: $VM_NAME ($VM_SIZE) in $LOCATION
Public IP:  $ip

Next:
  1. Point a DNS A record for chat.mie.ngo at $ip.
  2. Wait a few minutes for setup to finish, then:  ssh $ADMIN_USER@$ip
  3. Follow "Deploy on an Azure VM" in the repository README.
MSG
