# Step-by-Step Experiments

All commands assume context `kind-k8s-memory-lab` and namespace `k8s-memory-lab`. Run `make setup` first. Keep at most three terminals open: application logs, `watch-memory.sh`, and `watch-pod.sh`. Do not run several memory experiments at once; doing so contaminates comparisons and creates unnecessary pressure.

Write down your prediction before each experiment. Answers are kept separately in [answers.md](answers.md).

## 1. A request is not a runtime cap

### Question

What happens when a Pod with a 100 MiB request actually uses about 300 MiB while remaining below its 500 MiB limit?

### Prediction

Before starting, decide whether crossing 100 MiB will itself produce an event, throttling, a restart, or a kill.

### Commands

```bash
make exp1
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab get pod exp1-request-vs-limit -w
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab describe pod exp1-request-vs-limit
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab logs -f exp1-request-vs-limit
./scripts/watch-memory.sh exp1-request-vs-limit
```

If metrics-server is already installed:

```bash
kubectl --context kind-k8s-memory-lab top pod -n k8s-memory-lab exp1-request-vs-limit
```

`Metrics API not available` is an acceptable result; the lab does not install metrics-server. Raw cgroup accounting is the primary observation.

### What to watch

Compare resources in `describe` with `memory.current`, `memory.max`, and `anon`. `memory.max` should be about 500 MiB in bytes, while stabilized `memory.current` should be clearly above 100 MiB. Overhead and sampling mean it will not equal exactly 300 MiB.

### Expected behavior

The Pod remains Running. The scheduler uses the request before startup, but the kernel does not apply it as a runtime limit. The limit becomes `memory.max`; crossing the request alone does not create a cgroup event. A request also does not mean that a physical 100 MiB block was reserved and occupied in advance.

### Questions for me

1. Which subsystem used the request when placing the Pod?
2. Where can you see the actual runtime cap?
3. Why do `memory.current` and the application's `allocated` value differ?

Cleanup: `make clean-exp1`.

## 2. `memory.current`, `memory.stat`, and anonymous memory

### Question

Which memcg fields grow when a process faults in anonymous pages and retains references to them?

### Prediction

Write down whether growth should appear mainly in `anon` or `file`, and what might account for the difference between `anon` and `memory.current`.

### Commands

```bash
make exp2
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab logs -f exp2-anonymous-memory
./scripts/find-cgroup.sh exp2-anonymous-memory
./scripts/watch-memory.sh exp2-anonymous-memory
```

Raw inspection:

```bash
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab exec exp2-anonymous-memory -- sh -c '
  rel=$(awk -F: '\''$1=="0" {print $3}'\'' /proc/1/cgroup)
  base=/sys/fs/cgroup${rel}
  cat "$base/memory.current"
  cat "$base/memory.stat"
'
```

### What to watch

Application logs show 8 MiB steps and RSS. In the cgroup, watch `anon`, `kernel`, `pagetables`, and `memory.current`. Capture one sample while allocation is growing and another after `allocation complete`.

### Expected behavior

`anon` grows roughly with the touched heap. `memory.current` also includes runtime state, page tables, kernel memory, and other charges. Merely reserving virtual address space would not be enough; the workload writes to every 4 KiB page.

### Questions for me

1. Why does touching every page change the observation?
2. Why is one PID's RSS not a complete replacement for `memory.current`?
3. Which other fields explain part of the difference?

Cleanup: `make clean-exp2`.

## 3. File-backed memory and page cache

### Question

Can a large file increase memcg usage without creating an equally large Go heap?

### Prediction

Before starting, compare the expected growth of `file` and `anon` for a 256 MiB file.

### Commands

```bash
make exp3
./scripts/watch-memory.sh exp3-page-cache
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab logs exp3-page-cache
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab exec exp3-page-cache -- sh -c '
  rel=$(awk -F: '\''$1=="0" {print $3}'\'' /proc/1/cgroup)
  base=/sys/fs/cgroup${rel}
  awk '\''$1=="anon" || $1=="file" {print}'\'' "$base/memory.stat"
'
```

### What to watch

Compare `anon` with `file`, `inactive_file` with `active_file`, application RSS, and total `memory.current`. The file resides on a normal disk-backed `emptyDir`, not `emptyDir.medium: Memory`.

### Expected behavior

`file` grows substantially while `anon` stays close to the small runtime heap. The program reuses one 1 MiB buffer rather than reading the entire file into a slice. Page cache is still charged to the cgroup because it occupies physical pages on behalf of this workload, but clean cache remains reclaimable.

### Questions for me

1. Why is page cache included in `memory.current`?
2. Why does the file size not have to match the current `file` value exactly?
3. How would the result differ with a tmpfs-backed `emptyDir`?

Cleanup: `make clean-exp3`.

## 4. Reclaim before OOM

### Question

Must a process die immediately when the sum of recently created cache and a growing anonymous working set appears larger than `memory.max`?

### Prediction

Predict how `file`, `anon`, `memory.current`, and `max` will move when anonymous memory begins displacing file cache.

### Commands

```bash
make exp4
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab logs -f exp4-reclaim
INTERVAL=1 ./scripts/watch-memory.sh exp4-reclaim
```

Raw snapshot:

```bash
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab exec exp4-reclaim -- sh -c '
  rel=$(awk -F: '\''$1=="0" {print $3}'\'' /proc/1/cgroup); b=/sys/fs/cgroup${rel}
  cat "$b/memory.current"; egrep "^(anon|file|pgscan|pgsteal) " "$b/memory.stat"; cat "$b/memory.events"
'
```

### What to watch

At first, `file` should be near 160 MiB. Then `anon` grows toward 220 MiB under a 256 MiB limit. Look for decreasing file-backed cache, increasing reclaim counters when the kernel exports them at this level, `max` events, and a `memory.current` plateau near the limit.

### Expected behavior

The kernel usually reclaims a substantial portion of the cache and allows anonymous allocation to continue. Encountering `memory.max` on the charge path invokes reclaim; it is not an immediate kill. Exact reclaim amount and timing, active/inactive transitions, and even the final outcome are not guaranteed across kernels. If overhead is too large, the Pod may receive an OOM kill; that is still real kernel behavior rather than an application simulation.

### Questions for me

1. Which time-series observation demonstrates reclaim better than one `memory.current` sample?
2. Can `max` increase without `oom_kill`?
3. Why are anonymous pages usually harder to release than clean file cache?

Cleanup: `make clean-exp4`.

## 5. `memory.events` semantics

### Question

How do `max`, `oom`, and `oom_kill` differ, and what can happen to counters after a container restart?

### Prediction

Write down which counters may grow before the first kill, and whether `oom` and `oom_kill` must remain equal.

### Commands

The manifest provides a 20-second inspection window before allocation begins so you can save a baseline:

```bash
make exp5
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab wait --for=condition=Ready pod/exp5-memory-events --timeout=30s
./scripts/snapshot-memory-events.sh exp5-memory-events
./scripts/watch-memory.sh exp5-memory-events
```

In another terminal:

```bash
./scripts/watch-pod.sh exp5-memory-events
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab logs -f exp5-memory-events
```

After a restart, take another snapshot and compare files under `artifacts/` with `diff -u OLD NEW`.

### What to watch

Watch `memory.events`, `memory.events.local`, restart count, temporary container disappearance during restart, and the new container ID:

```bash
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab get pod exp5-memory-events -o jsonpath='{.status.containerStatuses[0].containerID}{"\n"}'
```

### Expected behavior

`max` counts charge attempts that first encountered the hard boundary; it does not mean a process was killed. `oom` records OOM conditions, while `oom_kill` records actual OOM victim kills, so they need not have a 1:1 relationship. Counters belong to the cgroup being read. After a restart, the runtime may create a new container cgroup with fresh counters, while the old cgroup may already be gone. Do not compare snapshots without confirming through the container ID and path that they refer to the same cgroup.

### Questions for me

1. Why is `max > 0` insufficient evidence of an OOM kill?
2. How does the container ID help interpret reset counters?
3. How does `memory.events.local` differ from the hierarchical file?

Cleanup: `make clean-exp5`.

## 6. Deterministic container OOM and restart

### Question

How does Kubernetes represent SIGKILL caused by a container cgroup OOM, and what does the Deployment do afterward?

### Prediction

Predict Pod phase, `lastState`, exit code, and restart count after the workload exceeds 128 MiB.

### Commands

```bash
make exp6
POD=$(kubectl --context kind-k8s-memory-lab -n k8s-memory-lab get pod -l app=exp6-oom-kill -o jsonpath='{.items[0].metadata.name}')
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab get pod "$POD" -w
./scripts/watch-pod.sh "$POD"
```

After the first restart:

```bash
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab describe pod "$POD"
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab get pod "$POD" -o yaml
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab get pod "$POD" -o jsonpath='{.status.containerStatuses[0].lastState.terminated.reason}{" exit="}{.status.containerStatuses[0].lastState.terminated.exitCode}{" restarts="}{.status.containerStatuses[0].restartCount}{"\n"}'
```

### What to watch

Look for `lastState.terminated.reason: OOMKilled`, `exitCode: 137`, restart count, and back-off events. The Deployment creates a Pod with `restartPolicy: Always`; kubelet restarts the container inside that Pod and does not necessarily create a new Pod.

### Expected behavior

Anonymous growth quickly exhausts `memory.max`. After reclaim fails, the kernel kills the process, the runtime and Kubernetes classify the termination as `OOMKilled`, and kubelet restarts the container. Exit code `137` means SIGKILL; only its combination with `OOMKilled` and cgroup evidence establishes OOM as the cause.

### Questions for me

1. Why is exit code 137 alone not proof of OOM?
2. Which value increases: Pod container restart count or Deployment replica count?
3. Where is the hard boundary that caused this OOM?

Cleanup: `make clean-exp6`.

## 7. Several processes in one cgroup

### Question

Must memcg OOM kill PID 1 and restart the container?

### Prediction

The parent allocates very little, A holds 60 MiB, and B grows from an initial 90 MiB. Write down the likely victim, but treat the prediction as a probability rather than a guarantee.

### Commands

```bash
make exp7
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab logs -f exp7-multiple-processes
./scripts/watch-pod.sh exp7-multiple-processes
```

Before pressure builds, quickly inspect processes and scores:

```bash
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab exec exp7-multiple-processes -- sh -c '
  ps -o pid,ppid,rss,args
  for d in /proc/[0-9]*; do
    p=${d##*/}; [ -r "$d/oom_score" ] || continue
    printf "pid=%s oom_score=%s oom_score_adj=%s cmd=" "$p" "$(cat "$d/oom_score")" "$(cat "$d/oom_score_adj")"
    tr "\000" " " < "$d/cmdline"; echo
  done
'
```

Also confirm the effective cgroup policy:

```bash
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab exec exp7-multiple-processes -- sh -c '
  rel=$(awk -F: '\''$1=="0" {print $3}'\'' /proc/1/cgroup)
  cat "/sys/fs/cgroup${rel}/memory.oom.group"
'
```

Repeat with `make clean-exp7 && make exp7` if useful.

### What to watch

The parent logs every worker PID and the result of `wait`. If the kernel kills worker B, PID 1 remains alive, the container remains Running, and restart count stays at 0. A different victim is possible because Linux does not guarantee an exact selection.

### Expected behavior

All processes in the container share one memcg and compete under the same `memory.max`. This disposable cluster intentionally sets kubelet `singleProcessOOMKill: true`, so `memory.oom.group` should be `0`: the OOM killer selects a task, and killing a child does not automatically terminate PID 1. User space sees SIGKILL but cannot prove by itself that OOM caused it. The manifest does not modify `oom_score_adj` or otherwise force the victim.

If you move the manifest to a cluster with `memory.oom.group=1`, the kernel must treat the container cgroup as one unit and kill all its tasks. In that case, expect the entire container to be `OOMKilled` instead of observing a surviving parent. That is another valid modern cgroup v2 outcome and must be explained by effective policy, not QoS or an accidental choice of PID 1.

### Questions for me

1. Why might Kubernetes leave restart count unchanged after `oom_kill`?
2. How does the shared container cgroup differ from per-process RSS?
3. What evidence besides the parent log supports a memcg OOM conclusion?

Cleanup: `make clean-exp7`.

## 8. QoS and `oom_score_adj`

### Question

Which resource configurations produce the three QoS classes, and how does kubelet reflect policy in process badness adjustment?

### Prediction

Write down the expected class for each Pod and the relative ordering of `oom_score_adj`, without turning that ordering into a promise about the exact victim.

### Commands

```bash
make exp8
for p in exp8-guaranteed exp8-burstable exp8-besteffort; do
  kubectl --context kind-k8s-memory-lab -n k8s-memory-lab get pod "$p" -o jsonpath='{.metadata.name}{" qos="}{.status.qosClass}{"\n"}'
  kubectl --context kind-k8s-memory-lab -n k8s-memory-lab exec "$p" -- sh -c 'printf "pid=1 score="; cat /proc/1/oom_score; printf "adj="; cat /proc/1/oom_score_adj'
done
```

Inspect the resource specifications:

```bash
kubectl --context kind-k8s-memory-lab -n k8s-memory-lab get pods -l lab.k8s.io/experiment=08 -o custom-columns=NAME:.metadata.name,QOS:.status.qosClass,REQUEST:.spec.containers[0].resources.requests.memory,LIMIT:.spec.containers[0].resources.limits.memory
```

### What to watch

Guaranteed has equal CPU and memory requests and limits. Burstable has memory request < limit and no equal CPU pair. BestEffort has no resources. Compare `/proc/1/oom_score_adj` with the current `oom_score`.

### Expected behavior

The statuses should be Guaranteed, Burstable, and BestEffort. Kubelet attempts to protect Guaranteed workloads more strongly, computes an adjustment for Burstable, and gives BestEffort a high adjustment. However, the visible QoS label does not completely determine the Linux OOM victim: memory footprint, allowed memory set, score adjustment, and kernel context also matter. Kubelet eviction additionally considers priority and usage relative to requests.

### Questions for me

1. Why does the Guaranteed Pod also specify equal CPU request and limit?
2. How does `oom_score` differ from `oom_score_adj`?
3. Why is “BestEffort always dies first” an incorrect guarantee?

Cleanup: `make clean-exp8`.

## 9. Node MemoryPressure and kubelet eviction — manual, isolated cluster

> Potentially disruptive only to the disposable `k8s-memory-pressure` cluster. Do not apply this configuration to a working cluster. The script does not change Docker Desktop settings or try to fill the VM.

### Question

How does kubelet node-pressure eviction differ from a container hitting its own `memory.max`, and from Linux global OOM?

### Prediction

Predict Pod reason and phase, restart count, node condition, and whether `OOMKilled` will appear.

### Commands

First inspect the budget and configuration:

```bash
./scripts/exp9-budget.sh
cat kind/pressure-cluster.yaml
make build
./scripts/create-pressure-cluster.sh
```

The configuration deliberately uses a high soft threshold, `memory.available < 75%`, with a 45-second grace period. This creates a kubelet pressure signal without a dangerous memory-filling workload. The Pod tolerates the NoSchedule memory-pressure taint so it can still be created after MemoryPressure appears.

```bash
kubectl --context kind-k8s-memory-pressure describe node k8s-memory-pressure-control-plane
kubectl --context kind-k8s-memory-pressure -n k8s-memory-lab get pod exp9-eviction-candidate -w
kubectl --context kind-k8s-memory-pressure -n k8s-memory-lab describe pod exp9-eviction-candidate
kubectl --context kind-k8s-memory-pressure -n k8s-memory-lab get events --sort-by=.lastTimestamp
docker logs k8s-memory-pressure-control-plane 2>&1 | grep -i -E 'evict|memorypressure|threshold'
```

Only diagnose kernel or global OOM; do not trigger it:

```bash
docker exec k8s-memory-pressure-control-plane dmesg | grep -i -E 'out of memory|oom-kill|killed process'
```

Access to `dmesg` may be restricted. If so, use `docker logs` and kubelet or containerd logs. Do not add a privileged workload merely to read the kernel log.

### What to watch

In `describe node`, look for `MemoryPressure=True`, the threshold, and the taint. After the grace period, the workload Pod should have `phase: Failed`, `reason: Evicted`, and an eviction message. It should not have `lastState.reason: OOMKilled` or a growing restart count caused by its own 128 MiB limit; it has no memory limit at all.

If your kubelet version does not evict the Pod, inspect the effective `/var/lib/kubelet/config.yaml`, available memory, and events. Threshold evaluation and timing vary by version. Do not compensate by running a multi-gigabyte allocator. It is acceptable to recreate the disposable cluster with a slightly higher soft percentage while retaining the 10% hard threshold.

### Expected behavior

Kubelet detects the threshold, sets the node condition and taint, and selects a non-static workload for eviction after the soft grace period. The evicted Pod is terminated by kubelet policy and remains Failed. A controller could create a replacement Pod, but a container restart inside this Pod is not the recovery mechanism. Global OOM occurs below Kubernetes policy and appears in the kernel log; forcing it inside the shared Docker VM is unsafe and unnecessary.

### Questions for me

1. Which field distinguishes an Evicted Pod from an OOMKilled container?
2. Why does `MemoryPressure=True` not prove Linux global OOM?
3. What would a Deployment do after eviction, and how does that differ from a container restart?
4. Why is an artificial threshold safer than filling the Docker VM?

Cleanup:

```bash
kind delete cluster --name k8s-memory-pressure
```

## Optional `oom_score_adj` experiment

The main experiments only read `/proc/<pid>/oom_score_adj`. Raising your own value is usually permitted, while lowering it—especially toward `-1000`—requires `CAP_SYS_RESOURCE`; runtime policy may restrict all writes. The lab intentionally includes no privileged manifest. For a separate experiment, first test an ordinary disposable container:

```bash
docker run --rm alpine:3.23 sh -c 'echo 500 > /proc/self/oom_score_adj && cat /proc/self/oom_score_adj'
```

This demonstrates preference configuration without triggering global OOM. Do not add privileges for negative values without a separate analysis of necessity and risk.
