# Kubernetes Memory Lab for macOS

A hands-on lab for observing Kubernetes memory behavior through Linux cgroup v2. macOS only manages a Docker-compatible Linux VM here: allocations, page cache, reclaim, and OOM behavior all come from the Linux kernel inside that VM, while the workload containers run under containerd in a kind node.

The project deliberately does not turn every experiment into a single automated test. Run one experiment at a time, write down your prediction first, and then watch the application logs, Kubernetes state, and the selected cgroup's `memory.*` files together.

## What you will observe

- requests as scheduler and QoS inputs, but not runtime caps;
- limits as cgroup v2 `memory.max`, alongside actual `memory.current`;
- `anon` and `file` in `memory.stat`;
- real kernel reclaim of page cache;
- `max`, `oom`, and `oom_kill` in `memory.events`;
- `OOMKilled`, exit code 137, and restart count;
- multiple processes in one memcg and their `oom_score[_adj]` values;
- Guaranteed, Burstable, and BestEffort QoS;
- the distinct mechanisms of cgroup OOM, Linux global OOM, and kubelet eviction.

The complete walkthrough for every experiment is in [docs/experiments.md](docs/experiments.md). The theory and layer model are in [docs/concepts.md](docs/concepts.md). Self-check answers are hidden in [docs/answers.md](docs/answers.md).

## Experiment roadmap

This section explains the purpose and expected conclusion of every experiment. The detailed manual contains exact commands, predictions, observation fields, cleanup steps, and self-check questions.

### Experiment 1 — A request is not a runtime memory cap

- **What we do:** run a Burstable Pod with a 100 MiB request and a 500 MiB limit, then allocate and hold about 300 MiB of anonymous memory.
- **How we verify it:** compare the Pod resource specification with `memory.current`, `memory.max`, `anon`, application RSS, Pod state, and restart count. Use `make exp1`, `find-cgroup.sh`, and `watch-memory.sh`.
- **Conclusion:** memory usage may legitimately exceed the request. The request guides scheduling and policy; it is not a physical reservation or runtime boundary. The limit is represented by `memory.max`.

### Experiment 2 — Anonymous memory accounting

- **What we do:** progressively allocate 192 MiB, write to every 4 KiB page, retain every allocation, and keep the process alive.
- **How we verify it:** compare application allocation and RSS with `memory.current` and selected `memory.stat` fields, especially `anon`, `kernel`, and `pagetables`.
- **Conclusion:** touched heap pages are charged primarily as anonymous memory. `memory.current` is larger than the application payload because it includes all memory charged to the cgroup, not only one process's heap or RSS.

### Experiment 3 — File-backed memory and page cache

- **What we do:** create and sequentially read a 256 MiB file with one reusable 1 MiB buffer on a disk-backed `emptyDir`.
- **How we verify it:** observe `anon`, `file`, active and inactive file pages, application RSS, and total `memory.current` before and after the read.
- **Conclusion:** page cache is charged to the workload's cgroup and contributes to its memory usage even though it is not an equally large Go heap. Clean file cache remains reclaimable.

### Experiment 4 — Kernel reclaim before OOM

- **What we do:** first populate about 160 MiB of page cache, then grow anonymous memory toward 220 MiB inside a cgroup limited to 256 MiB.
- **How we verify it:** watch `file` shrink while `anon` grows, observe `memory.current` near the limit, and inspect reclaim-related `memory.stat` fields and `memory.events`.
- **Conclusion:** approaching or encountering `memory.max` does not require an immediate kill. The kernel can reclaim file cache and allow an allocation to continue. Exact timing and reclaim amounts are not deterministic.

### Experiment 5 — Understanding `memory.events`

- **What we do:** save baseline counters, then repeatedly grow memory until the 128 MiB limit is encountered and the container restarts.
- **How we verify it:** take snapshots of `memory.events` and `memory.events.local`, watch `max`, `oom`, and `oom_kill`, and correlate them with container IDs and restart count.
- **Conclusion:** `max` does not mean a process was killed, and `oom` is distinct from `oom_kill`. Counters belong to a particular cgroup; a newly created container cgroup may start with fresh values after restart.

### Experiment 6 — Deterministic `OOMKilled` and exit code 137

- **What we do:** run an unbounded anonymous allocator in a Deployment whose container has a 128 MiB memory limit.
- **How we verify it:** watch the Pod, inspect `lastState.terminated`, and confirm `reason: OOMKilled`, exit code 137, and an increasing container restart count.
- **Conclusion:** a container cgroup OOM can lead to SIGKILL, Kubernetes `OOMKilled`, and a kubelet restart. Exit code 137 only proves SIGKILL; it is not OOM evidence by itself.

### Experiment 7 — Several processes in one container cgroup

- **What we do:** run PID 1 plus workers A and B in one container. A holds 60 MiB, while B grows from 90 MiB until the shared 220 MiB limit causes memcg OOM.
- **How we verify it:** inspect all PIDs, RSS, `oom_score`, `oom_score_adj`, `memory.oom.group`, and `memory.events`; then observe the parent's `wait` result, Pod phase, and restart count.
- **Conclusion:** with this lab's `memory.oom.group=0`, the kernel may kill a child while PID 1 and the container remain alive. With `memory.oom.group=1`, killing the container cgroup as one unit is the expected alternative behavior. Exact victim selection is not guaranteed.

### Experiment 8 — Kubernetes QoS and OOM score adjustment

- **What we do:** run one correctly configured Guaranteed Pod, one Burstable Pod, and one BestEffort Pod.
- **How we verify it:** query `.status.qosClass`, inspect each resource specification, and compare `/proc/1/oom_score` with `/proc/1/oom_score_adj`.
- **Conclusion:** Kubernetes uses requests, limits, and QoS when influencing OOM and eviction policy, but the QoS label alone does not fully determine the victim. Footprint, priority, score adjustment, kernel context, and eviction policy also matter.

### Experiment 9 — Node MemoryPressure and kubelet eviction

- **What we do:** manually create a separate disposable kind cluster with an intentionally high soft eviction threshold, then run a small eviction candidate. We do not fill the Docker VM with memory.
- **How we verify it:** inspect the node's `MemoryPressure` condition and taint, Pod phase and reason, Kubernetes events, and kubelet logs. Kernel logs are inspected only for diagnosis; global OOM is not deliberately triggered.
- **Conclusion:** kubelet eviction produces an Evicted Pod and is different from a container restart caused by its own `memory.max`. Linux global OOM is a third mechanism below Kubernetes policy. This experiment is manual because node-pressure work is potentially disruptive.

### Optional experiment — `oom_score_adj`

- **What we do:** in a standalone disposable Linux container, attempt to raise the current process's `oom_score_adj` without adding privilege.
- **How we verify it:** read the value back from `/proc/self/oom_score_adj`; do not trigger global OOM merely to prove the setting.
- **Conclusion:** `oom_score_adj` changes victim preference, but permissions may restrict writes, especially negative values. The main lab does not require privileged containers for this demonstration.

## Prerequisites and environment verification

You need `docker`, `kind`, `kubectl`, Go, and at least 4 GiB of RAM visible to the Docker Linux VM. The script never changes global Docker Desktop settings:

```bash
make prerequisites
```

It verifies that `docker info` works, Docker uses cgroup v2, and the VM exposes enough RAM. After cluster creation, `setup.sh` also verifies that `/sys/fs/cgroup` in the kind node has filesystem type `cgroup2fs`.

If the active environment is not Docker Desktop—for example, OrbStack—the script prints a warning. The lab can still work if that daemon provides Linux and cgroup v2, but the results apply to that VM implementation.

## Quick start

```bash
make setup
make exp1
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab get pod exp1-request-vs-limit -w
./scripts/find-cgroup.sh exp1-request-vs-limit
COUNT=5 ./scripts/watch-memory.sh exp1-request-vs-limit
```

`make setup` verifies prerequisites, builds `memory-lab:dev`, creates `k8s-memory-lab`, loads the image into kind, and creates the namespace. The image uses a local lab tag and `imagePullPolicy: Never`, so no registry is required.

The kind node is pinned by digest to Kubernetes v1.34.8. This is reproducible and stays within the supported ±1 minor skew for the detected local `kubectl v1.33`. If you change the node image or kubectl version, `setup.sh` checks the skew again.

Every step can also be run manually:

```bash
docker build -t memory-lab:dev apps/memory-lab
kind create cluster --name k8s-memory-lab --config kind/cluster.yaml --wait 120s
kind load docker-image memory-lab:dev --name k8s-memory-lab
kubectl --context kind-k8s-memory-lab apply -f manifests/namespace.yaml
kubectl --context kind-k8s-memory-lab apply -f manifests/02-anonymous-memory/
```

## Go workload

A single binary implements several modes:

```bash
memory-lab anon --total=400Mi --step=10Mi --interval=500ms --hold
memory-lab anon --step=10Mi --interval=250ms
memory-lab file-read --file=/data/test.bin --size=256Mi --hold
memory-lab mixed --anon=220Mi --file-size=160Mi --hold
memory-lab parent --workers=A:60Mi,B:90Mi --grow=B
```

`anon` writes to one byte in every 4 KiB page and retains all slices, so it does more than reserve virtual address space. RSS is read from `/proc/self/status`.

`file-read` writes and sequentially reads a file with one reusable 1 MiB buffer. It deliberately avoids `io.ReadAll` and does not create a heap as large as the file: most of the observed growth should be Linux page cache (`file`). The cache remains reclaimable and may shrink while the process is alive and the file still exists.

`parent` starts real child processes and prints their PIDs, allocations, and user-space `wait(2)` results. It does not artificially choose an OOM victim.

## Three observation channels

It is useful to keep up to three terminals open:

```bash
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab logs -f POD
./scripts/watch-memory.sh POD [CONTAINER]
./scripts/watch-pod.sh POD
```

`watch-memory.sh` does not guess the cgroup path. On every iteration it reads `/proc/1/cgroup`, resolves the path under `/sys/fs/cgroup`, verifies it, and prints the underlying `memory.*` values. For a detailed mapping from the container PID to the node-side PID and cgroup, run:

```bash
./scripts/find-cgroup.sh POD [CONTAINER]
```

Raw commands inside a Pod:

```bash
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab exec POD -- sh
cat /proc/1/cgroup
CG=$(awk -F: '$1 == "0" {print $3}' /proc/1/cgroup)
BASE="/sys/fs/cgroup${CG}"
cat "$BASE/memory.current"
cat "$BASE/memory.max"
cat "$BASE/memory.stat"
cat "$BASE/memory.events"
cat "$BASE/memory.events.local"
```

In a private cgroup namespace, `CG` is often `/`. That does not mean the root of the entire VM: `/sys/fs/cgroup` is also namespaced and is commonly mounted at the container cgroup's root. `find-cgroup.sh` shows the node-side view separately.

## Make targets

```text
make setup       verify + build + cluster + load-image
make build       build the container image
make test        run Go race tests and vet
make validate    run Go checks and client-side YAML validation
make verify-safe sequentially verify experiments 1–8; cluster/image must exist
make cluster     create the normal cluster only if absent
make load-image  load the local image into kind
make exp1..exp8  clean and apply one safe experiment
make exp9        print the manual-only instruction
make status      show prerequisites, versions, nodes, and Pods
make cleanup     delete both lab clusters and generated artifacts
```

Every `make expN` from 1 through 8 has a corresponding `make clean-expN`. Node pressure uses its own `k8s-memory-pressure` cluster and is only started manually after reading experiment 9.

## Safety

- Normal limits are 96–500 MiB; no workload tries to fill the entire VM.
- Containers run as non-root, disallow privilege escalation, and drop all capabilities.
- Reading cgroup data does not require a privileged Pod.
- The normal disposable cluster explicitly enables kubelet `singleProcessOOMKill: true`, so experiment 7 gets `memory.oom.group=0`. Without it, modern cgroup v2 nodes often kill the container cgroup as one unit.
- Experiment 9 uses an intentionally high kubelet soft-eviction threshold instead of allocating gigabytes of pressure memory.
- The lab deliberately does not force global OOM. Under macOS with Docker Desktop or kind, doing so could kill the kind node or affect other containers in the VM.
- Exact reclaim timing, accounting values, and OOM victim selection depend on Linux, the kernel, containerd, and Kubernetes. The documentation does not promise exact numbers.

Complete cleanup:

```bash
make cleanup
```
