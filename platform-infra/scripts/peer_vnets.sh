#!/usr/bin/env bash
###############################################################################
# peer_vnets.sh — Discover private networking in a target resource group and
# create VNet peering + private DNS zone links from the dev VM VNet.
#
# Usage:
#   bash platform-infra/scripts/peer_vnets.sh \
#     --target-rg <procgen-resource-group> \
#     --devvm-rg  <devvm-resource-group>
#
# What it does:
#   1. Discovers the VNet in the dev VM resource group
#   2. Discovers the VNet in the target resource group
#   3. Creates bidirectional VNet peering (if not already peered)
#   4. Discovers all private DNS zones in the target resource group
#   5. Links each DNS zone to the dev VM VNet (if not already linked)
#
# Prerequisites:
#   - az login completed
#   - User has Network Contributor on both resource groups
#   - User has Private DNS Zone Contributor on the target resource group
###############################################################################

set -euo pipefail

# ── Parse arguments ─────────────────────────────────────────────────────────
TARGET_RG=""
DEVVM_RG=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target-rg|-t) TARGET_RG="$2"; shift 2 ;;
    --devvm-rg|-d)  DEVVM_RG="$2";  shift 2 ;;
    --help|-h)
      echo "Usage: $0 --target-rg <target-rg> --devvm-rg <devvm-rg>"
      exit 0
      ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
done

if [[ -z "$TARGET_RG" || -z "$DEVVM_RG" ]]; then
  echo "Usage: $0 --target-rg <target-rg> --devvm-rg <devvm-rg>" >&2
  exit 1
fi

echo "=== VNet Peering & DNS Zone Linking ==="
echo "Dev VM RG:  $DEVVM_RG"
echo "Target RG:  $TARGET_RG"
echo ""

# ── 1. Discover VNets ──────────────────────────────────────────────────────
echo "--- Discovering VNets ---"

DEVVM_VNET_NAME=$(az network vnet list --resource-group "$DEVVM_RG" \
  --query "[0].name" -o tsv 2>/dev/null || true)
DEVVM_VNET_ID=$(az network vnet list --resource-group "$DEVVM_RG" \
  --query "[0].id" -o tsv 2>/dev/null || true)

if [[ -z "$DEVVM_VNET_NAME" ]]; then
  echo "ERROR: No VNet found in dev VM resource group $DEVVM_RG" >&2
  exit 1
fi
echo "Dev VM VNet:  $DEVVM_VNET_NAME ($DEVVM_VNET_ID)"

TARGET_VNET_NAME=$(az network vnet list --resource-group "$TARGET_RG" \
  --query "[0].name" -o tsv 2>/dev/null || true)
TARGET_VNET_ID=$(az network vnet list --resource-group "$TARGET_RG" \
  --query "[0].id" -o tsv 2>/dev/null || true)

if [[ -z "$TARGET_VNET_NAME" ]]; then
  echo "WARNING: No VNet found in target resource group $TARGET_RG" >&2
  echo "Skipping VNet peering. Will still check for DNS zones."
  TARGET_VNET_ID=""
fi

if [[ -n "$TARGET_VNET_NAME" ]]; then
  echo "Target VNet: $TARGET_VNET_NAME ($TARGET_VNET_ID)"
fi
echo ""

# ── 2. Create VNet Peering ─────────────────────────────────────────────────
if [[ -n "$TARGET_VNET_ID" ]]; then
  echo "--- Creating VNet Peering ---"

  PEERING_NAME_FWD="peer-devvm-to-$(echo "$TARGET_VNET_NAME" | tr '[:upper:]' '[:lower:]')"
  PEERING_NAME_REV="peer-$(echo "$TARGET_VNET_NAME" | tr '[:upper:]' '[:lower:]')-to-devvm"

  # Forward: dev VM VNet → target VNet
  EXISTING_FWD=$(az network vnet peering list \
    --resource-group "$DEVVM_RG" --vnet-name "$DEVVM_VNET_NAME" \
    --query "[?remoteVirtualNetwork.id=='$TARGET_VNET_ID'].name" -o tsv 2>/dev/null || true)

  if [[ -n "$EXISTING_FWD" ]]; then
    echo "  Forward peering already exists: $EXISTING_FWD"
  else
    echo "  Creating forward peering: $DEVVM_VNET_NAME → $TARGET_VNET_NAME"
    az network vnet peering create \
      --name "$PEERING_NAME_FWD" \
      --resource-group "$DEVVM_RG" \
      --vnet-name "$DEVVM_VNET_NAME" \
      --remote-vnet "$TARGET_VNET_ID" \
      --allow-vnet-access true \
      --allow-forwarded-traffic false \
      --allow-gateway-transit false \
      -o none
    echo "  ✓ Forward peering created"
  fi

  # Reverse: target VNet → dev VM VNet
  EXISTING_REV=$(az network vnet peering list \
    --resource-group "$TARGET_RG" --vnet-name "$TARGET_VNET_NAME" \
    --query "[?remoteVirtualNetwork.id=='$DEVVM_VNET_ID'].name" -o tsv 2>/dev/null || true)

  if [[ -n "$EXISTING_REV" ]]; then
    echo "  Reverse peering already exists: $EXISTING_REV"
  else
    echo "  Creating reverse peering: $TARGET_VNET_NAME → $DEVVM_VNET_NAME"
    az network vnet peering create \
      --name "$PEERING_NAME_REV" \
      --resource-group "$TARGET_RG" \
      --vnet-name "$TARGET_VNET_NAME" \
      --remote-vnet "$DEVVM_VNET_ID" \
      --allow-vnet-access true \
      --allow-forwarded-traffic false \
      --allow-gateway-transit false \
      -o none
    echo "  ✓ Reverse peering created"
  fi
  echo ""
fi

# ── 3. Discover and Link Private DNS Zones ──────────────────────────────────
echo "--- Discovering Private DNS Zones in $TARGET_RG ---"

DNS_ZONES=$(az network private-dns zone list \
  --resource-group "$TARGET_RG" \
  --query "[].{name:name, id:id}" -o tsv 2>/dev/null || true)

if [[ -z "$DNS_ZONES" ]]; then
  echo "No private DNS zones found in $TARGET_RG"
else
  ZONE_COUNT=0
  LINKED_COUNT=0
  CREATED_COUNT=0

  while IFS=$'\t' read -r ZONE_NAME ZONE_ID; do
    ZONE_COUNT=$((ZONE_COUNT + 1))

    # Check if a link to the dev VM VNet already exists
    LINK_NAME="link-devvm-$(echo "$DEVVM_VNET_NAME" | tr '[:upper:]' '[:lower:]')"

    EXISTING_LINK=$(az network private-dns link vnet list \
      --resource-group "$TARGET_RG" --zone-name "$ZONE_NAME" \
      --query "[?virtualNetwork.id=='$DEVVM_VNET_ID'].name" -o tsv 2>/dev/null || true)

    if [[ -n "$EXISTING_LINK" ]]; then
      echo "  ✓ $ZONE_NAME — already linked ($EXISTING_LINK)"
      LINKED_COUNT=$((LINKED_COUNT + 1))
    else
      echo "  → Linking $ZONE_NAME to $DEVVM_VNET_NAME..."
      az network private-dns link vnet create \
        --name "$LINK_NAME" \
        --resource-group "$TARGET_RG" \
        --zone-name "$ZONE_NAME" \
        --virtual-network "$DEVVM_VNET_ID" \
        --registration-enabled false \
        -o none
      echo "    ✓ Linked"
      CREATED_COUNT=$((CREATED_COUNT + 1))
    fi
  done <<< "$DNS_ZONES"

  echo ""
  echo "DNS zones found: $ZONE_COUNT"
  echo "Already linked:  $LINKED_COUNT"
  echo "Newly linked:    $CREATED_COUNT"
fi

echo ""
echo "=== Done ==="
echo ""
echo "The dev VM can now resolve private endpoints in $TARGET_RG via:"
echo "  VNet peering:     $DEVVM_VNET_NAME ↔ ${TARGET_VNET_NAME:-<none>}"
echo "  DNS zone links:   All privatelink.* zones linked to $DEVVM_VNET_NAME"
