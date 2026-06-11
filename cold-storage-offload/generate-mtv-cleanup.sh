#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DATA_DIR="$SCRIPT_DIR"

usage() {
  echo "Usage: $0 [-d DATA_DIR]"
  echo ""
  echo "Generates mtv-cleanup.json from cluster JSON exports."
  echo ""
  echo "Options:"
  echo "  -d DATA_DIR   Directory containing input JSON files and where"
  echo "                mtv-cleanup.json will be written (default: script dir)"
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -d)         DATA_DIR="$(cd "$2" && pwd)"; shift 2 ;;
    -h|--help)  usage ;;
    *)          echo "Unknown option: $1" >&2; usage ;;
  esac
done

cd "$DATA_DIR"

for f in pvcs.json pvs.json pods.json vms.json vxvp.json; do
  if [[ ! -f "$f" ]]; then
    echo "ERROR: $f not found in $DATA_DIR" >&2
    exit 1
  fi
done

TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

echo "Step 1/7: Building PV lookup (pv-name -> migr-pvc name)..."
jq '
  [ .items[]
    | select(.spec.claimRef != null)
    | { key: .metadata.name, value: .spec.claimRef.name }
  ] | from_entries
' pvs.json > "$TMPDIR/pv_to_migr.json"

echo "Step 2/7: Building pod-to-pvc lookup (pvc-name -> [pod names])..."
jq '
  [ .items[]
    | .metadata.name as $pod
    | (.spec.volumes // [])[]
    | select(.persistentVolumeClaim != null)
    | { pvc: .persistentVolumeClaim.claimName, pod: $pod }
  ]
  | group_by(.pvc)
  | map({ key: .[0].pvc, value: ([.[].pod] | unique) })
  | from_entries
' pods.json > "$TMPDIR/pvc_to_pods.json"

echo "Step 3/7: Building VM-to-pvc lookup (pvc-name -> [vm names])..."
jq '
  [ .items[]
    | .metadata.name as $vm
    | (.spec.template.spec.volumes // [])[]
    | select(.persistentVolumeClaim != null)
    | { pvc: .persistentVolumeClaim.claimName, vm: $vm }
  ]
  | group_by(.pvc)
  | map({ key: .[0].pvc, value: ([.[].vm] | unique) })
  | from_entries
' vms.json > "$TMPDIR/pvc_to_vms.json"

echo "Step 4/7: Building populator pod lookup (prime-pvc -> migr-pvc via pvcName label)..."
jq '
  [ .items[]
    | select(.metadata.name | startswith("populate-"))
    | select(.metadata.labels.pvcName != null)
    | { key: ("prime-" + (.metadata.name | ltrimstr("populate-"))),
        value: .metadata.labels.pvcName }
  ] | from_entries
' pods.json > "$TMPDIR/prime_to_migr_via_pod.json"

echo "Step 5/7: Building VXVP lookup (migr-pvc name -> vxvp name)..."
jq '
  [ .items[]
    | { key: .metadata.name, value: .metadata.name }
  ] | from_entries
' vxvp.json > "$TMPDIR/vxvp_lookup.json"

echo "Step 6/7: Joining data for all prime-* PVCs..."
jq \
  --slurpfile pv_to_migr "$TMPDIR/pv_to_migr.json" \
  --slurpfile pvc_to_pods "$TMPDIR/pvc_to_pods.json" \
  --slurpfile pvc_to_vms "$TMPDIR/pvc_to_vms.json" \
  --slurpfile vxvp "$TMPDIR/vxvp_lookup.json" \
  --slurpfile pod_migr "$TMPDIR/prime_to_migr_via_pod.json" \
  '
  [ .items[]
    | select(.metadata.name | startswith("prime-"))
    | .metadata.name as $prime
    | (.spec.volumeName // null) as $pv
    | (if $pv then $pv_to_migr[0][$pv] // null else null end)
    | (if . and (. | startswith("prime-")) then
        $pod_migr[0][$prime] // null
      else . end) as $migr
    | {
        "prime-pvc": $prime,
        "pv":        ($pv // null),
        "migr-pvc":  $migr,
        "prime-pods": ($pvc_to_pods[0][$prime] // []),
        "migr-pods":  (if $migr then ($pvc_to_pods[0][$migr] // []) else [] end),
        "vms":        (if $migr then ($pvc_to_vms[0][$migr]  // []) else [] end),
        "vxvp":       (if $migr then ($vxvp[0][$migr] // null) else null end)
      }
  ]
' pvcs.json > "$TMPDIR/prime_entries.json"

echo "Step 7/7: Adding orphan migr-* PVCs..."
jq \
  --slurpfile prime_entries "$TMPDIR/prime_entries.json" \
  --slurpfile pvc_to_pods "$TMPDIR/pvc_to_pods.json" \
  --slurpfile pvc_to_vms "$TMPDIR/pvc_to_vms.json" \
  --slurpfile vxvp "$TMPDIR/vxvp_lookup.json" \
  '
  ($prime_entries[0] | [.[] | select(."migr-pvc" != null) | ."migr-pvc"] | unique) as $claimed
  | [
      .items[]
      | select(.metadata.name | startswith("migr-"))
      | .metadata.name as $migr
      | select([$claimed[] | select(. == $migr)] | length == 0)
      | (.spec.volumeName // null) as $pv
      | {
          "prime-pvc": null,
          "pv":        ($pv // null),
          "migr-pvc":  $migr,
          "prime-pods": [],
          "migr-pods":  ($pvc_to_pods[0][$migr] // []),
          "vms":        ($pvc_to_vms[0][$migr]  // []),
          "vxvp":       ($vxvp[0][$migr] // null)
        }
    ]
' pvcs.json > "$TMPDIR/orphan_entries.json"

jq -s '.[0] + .[1]' "$TMPDIR/prime_entries.json" "$TMPDIR/orphan_entries.json" > mtv-cleanup.json

jq -r '[.[] | select(
  (.pv != null) and (
    (."migr-pvc" == null) or
    (."migr-pvc" != null and (.vms | length == 0))
  )
) | .pv] | unique | .[]' mtv-cleanup.json > pvs-to-delete.txt

echo ""
echo "Generated mtv-cleanup.json, pvs-to-delete.txt"
echo "=========================="
jq -r '
  "prime-pvcs:             \([.[] | select(."prime-pvc" != null)] | length)",
  "migr pvcs w/o prime:    \([.[] | select(."prime-pvc" == null)] | length)",
  "prime-pods:             \([.[]["prime-pods"][]] | length)",
  "migr-pvcs:              \([.[] | select(."migr-pvc" != null)] | length)",
  "migr-pvcs without a vm: \([.[] | select(."migr-pvc" != null and (.vms | length == 0) and (."migr-pvc" | startswith("migr-")))] | length)",
  "migration-plan-* pods:  \([.[]["migr-pods"][] | select(startswith("migration-plan-"))] | unique | length)",
  "vxvp to delete:         \([.[] | select(.vxvp != null) | .vxvp] | unique | length)"
' mtv-cleanup.json
echo "pvs to delete:          $(wc -l < pvs-to-delete.txt)"
