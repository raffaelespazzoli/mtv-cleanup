# Cold Storage Offload

the general structure that we are tring to cleanup for this mtv migration type if the following

![MTV migration structure](./cold-storage-offload.png)

from the correct namespace run the following commads

```sh
pvcs.json as the output of "kubectl get pvc -o json > pvcs.json"
pvs.json as the output of "kubectl get pv -o json > pvs.json"
pods.json as the output of "kubectl get pod -o json > pods.json"
vms.json as the output of "kubectl get vm -o json > vms.json"
dvs.json as the output of "kubectl get datavolume -o json > dvs.json"
vxvp.json as the output of "kubectl get VSphereXcopyVolumePopulator -o json > vxvp.json
```

(you can imprve the scripts and have these run by the script automatically)

Then run

```sh
./generate-mtv-cleanup.sh -d /path/to/generated-files
```

this commads will output `mtv-cleaup-json` with the find mtv plan related structure a d `pvs-to-delete.txt` with the list of PVs that will be deleted if proceeding with the plan

when ready run

```sh
mtv-cleanup.sh [--dry-run] -d /path/to/generated-files
```

this commands will output `deleted-pvs.yaml` which contains the list of deleted pv