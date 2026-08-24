# Memory Model and System Layers

## Four layers

```text
macOS
  └─ Docker Desktop or another Linux VM
       └─ kind node (Docker container, containerd + kubelet)
            └─ Pod cgroup
                 └─ container cgroup
                      ├─ PID 1
                      ├─ worker A
                      └─ worker B
```

Linux memory accounting begins inside the VM, not on macOS. Docker places or limits the kind node container; kubelet and containerd create nested cgroup v2 hierarchies for Pods and containers. A workload's cgroup namespace may hide the node-side path prefix. The same cgroup can therefore appear as `/` inside the container and as a long `kubepods.slice/...` path in the kind node.

## Main cgroup v2 files

- `memory.current`: current memory charged to the cgroup and its descendants. It is not the RSS of one process.
- `memory.max`: the hard limit, or `max` when unlimited. Reaching it can first invoke reclaim; it does not guarantee an immediate kill.
- `memory.stat`: categories such as `anon`, `file`, `kernel`, `sock`, page tables, active/inactive lists, and reclaim counters. The exact field set depends on the kernel.
- `memory.events`: hierarchical cgroup events; `memory.events.local` contains local-only events when the kernel provides it.
- `memory.low` and `memory.min`: best-effort and hard memory-protection hints. Do not assume they map to requests without checking the cluster's actual MemoryQoS configuration.
- `memory.high`: a throttling and reclaim boundary, not a hard OOM limit. Kubernetes may leave it unset.
- `memory.swap.*`: memcg swap accounting and limits. Swap availability depends on the VM, kubelet, and runtime.
- `memory.oom.group`: `1` asks the kernel to treat the cgroup as one OOM unit; `0` allows selection of an individual task.

`anon` includes anonymous mappings and heap memory. `file` includes file-backed page cache. Page cache is charged to a cgroup because I/O initiated by that cgroup brought the pages into physical memory. Unlike anonymous pages that a process still needs, clean file cache can usually be reclaimed and read from storage again.

## Requests, limits, and QoS

A memory request is an input to scheduling, node allocatable placement, QoS, and eviction policy. It is not a preallocated physical block and not a runtime boundary. A memory limit is normally translated by the runtime into `memory.max` for the container cgroup.

QoS is computed for the Pod:

- Guaranteed: every container has CPU and memory requests and limits, and each corresponding request equals its limit;
- BestEffort: no container has CPU or memory requests or limits;
- Burstable: every other resource configuration that is not Guaranteed.

Kubelet configures `oom_score_adj` to protect higher-priority or better-provisioned workloads during node-level OOM. The exact calculation depends on QoS, requests, actual usage, and Kubernetes version. It is not a strict victim queue: Linux OOM badness uses more information, while kubelet eviction is a separate policy involving signals, thresholds, priority, usage relative to requests, and other factors.

## Three distinct mechanisms

| Mechanism | Trigger scope | Typical result | Evidence |
|---|---|---|---|
| cgroup OOM | an allocation cannot fit under `memory.max` after reclaim | the kernel sends SIGKILL to one or more processes; the container may become `OOMKilled` | container `lastState`, cgroup `memory.events`, runtime state |
| Linux global/node OOM | the Linux VM or node cannot satisfy an allocation | the kernel OOM killer selects a victim in the available hierarchy; the node may become unstable | kind-node `dmesg` or kernel journal, runtime and kubelet logs |
| kubelet eviction | an eviction signal crosses a configured threshold | kubelet terminates a Pod and sets phase `Failed`, reason `Evicted` | `describe node`, `describe pod`, events, kubelet logs |

Exit code `137 = 128 + SIGKILL(9)` proves SIGKILL, not its cause. It can result from OOM, forced termination after a grace period, or a manual `kill -9`.

## MemoryQoS: observe, do not assume

Check the version and kubelet configuration:

```bash
kubectl --context kind-k8s-memory-lab version
docker exec k8s-memory-lab-control-plane cat /var/lib/kubelet/config.yaml | grep -i -E 'memory|cgroup'
```

Then read `memory.low`, `memory.min`, `memory.high`, and `memory.max` from the workload's actual cgroup. Feature status and the mapping from requests to cgroup controls have changed across releases, so this lab reports observed values rather than assuming them.

## Counters and cgroup lifetime

`memory.events` belongs to the cgroup being read. `max` counts occasions when usage was about to cross `memory.max`; the kernel may have reclaimed memory successfully and continued. `oom` counts OOM conditions, while `oom_kill` counts actual OOM victim kills, so they need not increase together.

After a restart, the runtime may create a new container cgroup with fresh counters. The old cgroup can disappear before you can inspect it. A Pod-level parent cgroup sometimes lives longer and aggregates descendant events, but you must verify its level instead of presenting it as the container cgroup.

For the multi-process experiment, the main kind cluster sets kubelet `singleProcessOOMKill: true`. On cgroup v2 this leaves container `memory.oom.group=0`, allowing the kernel to kill one worker. Always verify the effective policy: with `memory.oom.group=1`, every process in the container cgroup is killed together, and Kubernetes correctly reports a container OOM or restart. See the [kubelet configuration source](https://github.com/kubernetes/kubernetes/blob/master/pkg/kubelet/apis/config/types.go) and the [Linux cgroup v2 memory controller documentation](https://docs.kernel.org/admin-guide/cgroup-v2.html).
