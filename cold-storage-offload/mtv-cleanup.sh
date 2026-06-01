#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DATA_DIR="$SCRIPT_DIR"

DRY_RUN=false
NAMESPACE="vm-workload-non-prod"
INPUT="mtv-cleanup.json"

usage() {
  echo "Usage: $0 [--dry-run] [-n NAMESPACE] [-f INPUT_FILE] [-d DATA_DIR]"
  echo ""
  echo "Deletes MTV migration leftovers based on mtv-cleanup.json."
  echo ""
  echo "Resources deleted:"
  echo "  - All populator pods (populate-* pods)"
  echo "  - All migration-plan-* pods"
  echo "  - All prime-* PVCs"
  echo "  - migr-* PVCs that have no VM associated"
  echo ""
  echo "Options:"
  echo "  --dry-run       Print what would be deleted without actually deleting"
  echo "  -n NAMESPACE    Kubernetes namespace (default: $NAMESPACE)"
  echo "  -f INPUT_FILE   Path to mtv-cleanup.json (default: $INPUT)"
  echo "  -d DATA_DIR     Directory containing input files and where output"
  echo "                  will be written (default: script dir)"
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)  DRY_RUN=true; shift ;;
    -n)         NAMESPACE="$2"; shift 2 ;;
    -f)         INPUT="$2"; shift 2 ;;
    -d)         DATA_DIR="$(cd "$2" && pwd)"; shift 2 ;;
    -h|--help)  usage ;;
    *)          echo "Unknown option: $1" >&2; usage ;;
  esac
done

cd "$DATA_DIR"

if [[ ! -f "$INPUT" ]]; then
  echo "ERROR: $INPUT not found in $DATA_DIR. Run generate-vm-cleanup.sh first." >&2
  exit 1
fi

DELETED_PVCS_FILE="deleted-pvcs.yaml"
TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

run_kubectl() {
  if $DRY_RUN; then
    echo "[dry-run] kubectl delete $*"
  else
    kubectl delete "$@" || true
  fi
}

patch_remove_finalizer() {
  local finalizer="$1"
  shift
  local names=("$@")
  local total=${#names[@]}
  local patch='[{"op":"remove","path":"/metadata/finalizers/'

  if [[ $total -eq 0 ]]; then
    return
  fi

  for name in "${names[@]}"; do
    if $DRY_RUN; then
      echo "[dry-run] kubectl patch pvc $name -n $NAMESPACE --type=json -p remove $finalizer"
    else
      idx=$(kubectl get pvc "$name" -n "$NAMESPACE" -o json \
        | jq --arg f "$finalizer" '.metadata.finalizers | to_entries[] | select(.value == $f) | .key')
      if [[ -n "$idx" ]]; then
        kubectl patch pvc "$name" -n "$NAMESPACE" --type=json \
          -p "[{\"op\":\"remove\",\"path\":\"/metadata/finalizers/$idx\"}]" || true
      fi
    fi
  done
}

mapfile -t PRIME_PODS < <(jq -r '[.[]["prime-pods"][]] | unique | .[]' "$INPUT")
mapfile -t MIGR_PLAN_PODS < <(jq -r '[.[]["migr-pods"][] | select(startswith("migration-plan-"))] | unique | .[]' "$INPUT")
mapfile -t PRIME_PVCS < <(jq -r '[.[]["prime-pvc"]] | unique | .[]' "$INPUT")
mapfile -t ORPHAN_MIGR_PVCS < <(jq -r '[.[] | select(."migr-pvc" != null and (.vms | length == 0) and (."migr-pvc" | startswith("migr-"))) | ."migr-pvc"] | unique | .[]' "$INPUT")
mapfile -t VXVPS < <(jq -r '[.[] | select(."migr-pvc" != null and (.vms | length == 0) and (."migr-pvc" | startswith("migr-"))) | .vxvp | select(. != null)] | unique | .[]' "$INPUT")

echo "==================================="
echo "MTV Cleanup Summary"
echo "==================================="
echo "Namespace:              $NAMESPACE"
echo "Mode:                   $( $DRY_RUN && echo 'DRY RUN' || echo 'LIVE' )"
echo "-----------------------------------"
echo "Populator pods to delete:        ${#PRIME_PODS[@]}"
echo "migration-plan-* pods to delete: ${#MIGR_PLAN_PODS[@]}"
echo "VXVPs to delete:                 ${#VXVPS[@]}"
echo "Prime PVCs to delete:            ${#PRIME_PVCS[@]}"
echo "Orphan migr PVCs to delete:      ${#ORPHAN_MIGR_PVCS[@]}"
echo "==================================="
echo ""

mapfile -t ALL_PVS < <(jq -r '[.[] | select(
  (.pv != null) and (
    (."migr-pvc" == null) or
    (."migr-pvc" != null and (.vms | length == 0) and (."migr-pvc" | startswith("migr-")))
  )
) | .pv] | unique | .[]' "$INPUT")

echo "Saving ${#ALL_PVS[@]} PV definitions to $DELETED_PVCS_FILE..."
if command -v yq &>/dev/null && [[ -f pvs.json ]]; then
  printf '%s\n' "${ALL_PVS[@]}" \
    | jq -R -s 'split("\n") | map(select(. != "")) | map({key: ., value: true}) | from_entries' \
    > "$TMPDIR/pv_lookup.json"

  jq --slurpfile lookup "$TMPDIR/pv_lookup.json" \
    '[.items[] | select($lookup[0][.metadata.name])]' pvs.json \
    | yq -P '.[] | split_doc' - \
    >> "$DELETED_PVCS_FILE"
else
  echo "  (yq not available, fetching PVs from cluster)"
  for pv in "${ALL_PVS[@]}"; do
    echo "---" >> "$DELETED_PVCS_FILE"
    kubectl get pv "$pv" -o yaml >> "$DELETED_PVCS_FILE"
  done
fi

echo "Appended ${#ALL_PVS[@]} PV definitions to $DELETED_PVCS_FILE"
echo ""

BATCH=50

delete_in_batches() {
  local resource_type="$1"
  shift
  local names=("$@")
  local total=${#names[@]}

  if [[ $total -eq 0 ]]; then
    return
  fi

  for (( i=0; i<total; i+=BATCH )); do
    local batch=("${names[@]:i:BATCH}")
    local end=$(( i + ${#batch[@]} ))
    echo "  [$((i+1))..$end / $total]"
    run_kubectl "$resource_type" -n "$NAMESPACE" "${batch[@]}"
  done
}

echo "[1/6] Deleting ${#VXVPS[@]} VSphereXcopyVolumePopulators..."
delete_in_batches VSphereXcopyVolumePopulator "${VXVPS[@]}"
echo ""

echo "[2/6] Deleting ${#PRIME_PODS[@]} populator pods..."
delete_in_batches pod "${PRIME_PODS[@]}"
echo ""

echo "[3/6] Deleting ${#MIGR_PLAN_PODS[@]} migration-plan-* pods..."
delete_in_batches pod "${MIGR_PLAN_PODS[@]}"
echo ""

echo "[4/6] Deleting ${#PRIME_PVCS[@]} prime PVCs..."
delete_in_batches pvc "${PRIME_PVCS[@]}"
echo ""

echo "[5/6] Removing forklift finalizer from ${#ORPHAN_MIGR_PVCS[@]} orphan migr PVCs..."
patch_remove_finalizer "forklift.konveyor.io/populate-target-protection" "${ORPHAN_MIGR_PVCS[@]}"
echo ""

echo "[6/6] Deleting ${#ORPHAN_MIGR_PVCS[@]} orphan migr PVCs (no VM)..."
delete_in_batches pvc "${ORPHAN_MIGR_PVCS[@]}"
echo ""

echo "Done. ${#ALL_PVS[@]} PV definitions saved to $DELETED_PVCS_FILE"
