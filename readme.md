This project feature a few little utkities to help clean up MTV migration plans that mhgt have failed at different staged.

Supprted migration methods

- [cold storage offload](./cold-storage-offload/readme.md) 


see also engierring summary's of how MTV created objects are related

virt-v2v transfers disks (ShouldUseV2vForTransfer = true)

~~~
DURING Disk copy  [PhaseAllocateDisks + PhaseCopyDisksVirtV2V]
──────────────────────────────────────────────────────────────
OWNERSHIP
  DataVolume [created by Forklift] ──owns──► PVC [created by CDI] ──bound──► PV [created by CSI]
    (blank source - CDI provisions empty PVC, no importer Pod)
  virt-v2v Pod [created by Forklift]  (no owner ref - label-tracked)

MOUNTS
  virt-v2v Pod  ──mounts──► PVC  (all disk PVCs - writes disk data and converts guest OS)

FINALIZERS
  DataVolume  cdi.kubevirt.io/dataVolumeFinalizer  (released once blank PVC is provisioned)
  PVC         kubernetes.io/pvc-protection         (while virt-v2v Pod mounts it)
  PV          kubernetes.io/pv-protection          (while PVC is bound)


AFTER Create VM
───────────────
VirtualMachine [created by Forklift] ──owns──► PVC [created by CDI] ──bound──► PV [created by CSI]

FINALIZERS
  PVC  kubernetes.io/pvc-protection  (while VM mounts it)
  PV   kubernetes.io/pv-protection   (while PVC is bound)

DataVolume deleted ─► GC cascade

CDI VDDK transfers disks (ShouldUseV2vForTransfer = false)
DURING Disk copy  [PhaseCopyDisks]
──────────────────────────────────
OWNERSHIP
  DataVolume [created by Forklift] ──owns──► PVC [created by CDI] ──bound──► PV [created by CSI]
        └──owns──► importer Pod [created by CDI]
  virt-v2v Pod [created by Forklift]  (no owner ref - label-tracked)

MOUNTS
  importer Pod  ──mounts──► PVC  (VDDK network import, one pod per disk)
  virt-v2v Pod  ──mounts──► PVC  (all disk PVCs for inplace guest OS conversion, after import completes)

FINALIZERS
  DataVolume  cdi.kubevirt.io/dataVolumeFinalizer  (by CDI while VDDK import runs)
  PVC         kubernetes.io/pvc-protection         (while importer Pod or virt-v2v Pod mounts it)
  PV          kubernetes.io/pv-protection          (while PVC is bound)


AFTER Create VM
───────────────
VirtualMachine [created by Forklift] ──owns──► PVC [created by CDI] ──bound──► PV [created by CSI]

FINALIZERS
  PVC  kubernetes.io/pvc-protection  (while mounted by VM)
  PV   kubernetes.io/pv-protection   (while PVC is bound)

DataVolume deleted ─► CDI removes dataVolumeFinalizer ─► GC: importer Pod deleted

~~~

CDI VDDK transfers disks (ShouldUseV2vForTransfer = false)

~~~
DURING Disk copy  [PhaseCopyDisks]
──────────────────────────────────
OWNERSHIP
  DataVolume [created by Forklift] ──owns──► PVC [created by CDI] ──bound──► PV [created by CSI]
        └──owns──► importer Pod [created by CDI]
  virt-v2v Pod [created by Forklift]  (no owner ref - label-tracked)

MOUNTS
  importer Pod  ──mounts──► PVC  (VDDK network import, one pod per disk)
  virt-v2v Pod  ──mounts──► PVC  (all disk PVCs for inplace guest OS conversion, after import completes)

FINALIZERS
  DataVolume  cdi.kubevirt.io/dataVolumeFinalizer  (by CDI while VDDK import runs)
  PVC         kubernetes.io/pvc-protection         (while importer Pod or virt-v2v Pod mounts it)
  PV          kubernetes.io/pv-protection          (while PVC is bound)


AFTER Create VM
───────────────
VirtualMachine [created by Forklift] ──owns──► PVC [created by CDI] ──bound──► PV [created by CSI]

FINALIZERS
  PVC  kubernetes.io/pvc-protection  (while mounted by VM)
  PV   kubernetes.io/pv-protection   (while PVC is bound)

DataVolume deleted ─► CDI removes dataVolumeFinalizer ─► GC: importer Pod deleted
~~~

Cold migration - with storage offload

~~~
DURING Disk copy
────────────────
OWNERSHIP
  PVC [created by Forklift] ──bound──► PV [created by CSI]
     ├──owns──► VSphereXcopyVolumePopulator [created by Forklift]
     ├──owns──► prime PVC [created by Populator ctrl] ──bound──► PV [created by CSI]
     └──owns──► populate Pod [created by Populator ctrl]
  pvcinit Pod [created by Forklift]  (no owner ref - label-tracked)

MOUNTS
  populate Pod  ──mounts──► prime PVC
  pvcinit Pod   ──mounts──► PVC  (each pending populator PVC)

FINALIZERS
  PVC        kubernetes.io/pvc-protection  (while pvcinit Pod mounts it)
  prime PVC  kubernetes.io/pvc-protection  (while populate Pod mounts it)
  PV         kubernetes.io/pv-protection   (while prime PVC or target PVC is bound)

DataVolume NOT created


AFTER Create VM
───────────────
VirtualMachine [created by Forklift] ──owns──► PVC [created by Forklift] ──bound──► PV [created by CSI]

FINALIZERS
  PVC  kubernetes.io/pvc-protection  (while mounted by VM)
  PV   kubernetes.io/pv-protection   (while PVC is bound)

PVC owner transferred to VM ─► GC: VSphereXcopyVolumePopulator, prime PVC, populate Pod deleted
  Forklift tries to strip PVC finalizers (pvc.Finalizers = nil)
  in deletePopulatedPVC() on failure/cancel to unblock deletion
~~~

Warm migration - without storage offload

~~~
DURING Precopy loop
───────────────────
OWNERSHIP
  DataVolume [created by Forklift] ──owns──► PVC [created by CDI] ──bound──► PV [created by CSI]
        └──owns──► importer Pod [created by CDI]
  virt-v2v Pod [created by Forklift]  (no owner ref - label-tracked)

MOUNTS
  importer Pod  ──mounts──► PVC  (per disk, one pod per precopy, e.g. snapshot deltas)
  virt-v2v Pod  ──mounts──► PVC  (all disk PVCs, for guest inplace OS conversion)

FINALIZERS
  DataVolume  cdi.kubevirt.io/dataVolumeFinalizer   (by CDI while import runs, for each precopy)
  PVC         kubernetes.io/pvc-protection          (while importer Pod or virt-v2v Pod mounts it)
  PV          kubernetes.io/pv-protection           (while PVC is bound)


AFTER Create VM
───────────────
VirtualMachine [created by Forklift] ──owns──► PVC [created by CDI] ──bound──► PV [created by CSI]

FINALIZERS
  PVC  kubernetes.io/pvc-protection  (while mounted by VM)
  PV   kubernetes.io/pv-protection   (while PVC is bound)

DataVolume deleted ─► CDI removes dataVolumeFinalizer ─► GC: importer Pod deleted
~~~

Warm migration - with storage offload

~~~
DURING Initial copy
───────────────────
OWNERSHIP
  PVC [created by Forklift] ──bound──► PV [created by CSI]
     ├──owns──► VSphereXcopyVolumePopulator [created by Forklift]
     ├──owns──► prime PVC [created by Populator ctrl] ──bound──► PV [created by CSI]
     └──owns──► populate Pod [created by Populator ctrl]
  pvcinit Pod [created by Forklift]  (no owner ref - label-tracked)

MOUNTS
  populate Pod  ──mounts──► prime PVC
  pvcinit Pod   ──mounts──► PVC  (each pending populator PVC)

FINALIZERS
  PVC        kubernetes.io/pvc-protection  (while pvcinit Pod mounts it)
  prime PVC  kubernetes.io/pvc-protection  (while populate Pod mounts it)
  PV         kubernetes.io/pv-protection   (while prime PVC or target PVC is bound)


DURING Precopy loop
───────────────────
OWNERSHIP
  DataVolume [created by Forklift] ──owns──► PVC [created by Forklift] ──bound──► PV [created by CSI]
        │                                        ├──owns──► VSphereXcopyVolumePopulator [created by Forklift]
        │                                        ├──owns──► prime PVC [created by Populator ctrl] 
        │                                        └──owns──► populate Pod [created by Populator ctrl]
        └──owns──► importer Pod [created by CDI]
  virt-v2v Pod [created by Forklift]  (no owner ref - label-tracked)

MOUNTS
  importer Pod  ──mounts──► PVC  (per disk, one pod per precopy)
  virt-v2v Pod  ──mounts──► PVC  (all disk PVCs, inplace guest OS conversion)

FINALIZERS
  DataVolume  cdi.kubevirt.io/dataVolumeFinalizer  (held by CDI while each delta import runs)
  PVC         kubernetes.io/pvc-protection          (held while importer Pod or virt-v2v Pod mounts it)
  PV          kubernetes.io/pv-protection           (held while PVC is bound)


AFTER Create VM
───────────────
VirtualMachine [created by Forklift] ──owns──► PVC [created by Forklift] ──bound──► PV [created by CSI]

FINALIZERS
  PVC  kubernetes.io/pvc-protection  (while mounted by VM)
  PV   kubernetes.io/pv-protection   (while PVC is bound)

DataVolume deleted ─► CDI removes dataVolumeFinalizer ─► GC: importer Pod deleted
PVC owner transferred to VM ─► GC: VSphereXcopyVolumePopulator, prime PVC, populate Pod deleted
  Forklift strips PVC finalizers (pvc.Finalizers = nil) in deletePopulatedPVC() on failure/cancel to unblock deletion
~~~