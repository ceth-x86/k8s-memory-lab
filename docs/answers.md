# Self-Check Answers

Complete the questions in `experiments.md` before opening this page.

<details>
<summary>Experiment 1</summary>

The scheduler uses the request when selecting a node; kubelet also uses resources for QoS and policy. The runtime cap appears in `memory.max`. `memory.current` includes more than the Go payload: runtime heap metadata, stacks, page tables, executable or file-backed pages, and kernel charges.
</details>

<details>
<summary>Experiment 2</summary>

A virtual allocation does not require a physical page until a page fault occurs; writing to every page makes it resident and charged. RSS belongs to one process and uses a different decomposition, while memcg accounts for all processes plus kernel and file charges. Fields such as `kernel`, `pagetables`, `file`, and `sock` explain part of the difference.
</details>

<details>
<summary>Experiment 3</summary>

Page cache occupies physical memory and is charged to the cgroup that initiated the I/O. Its current size changes because of reclaim, writeback, and shared pages. A tmpfs or shmem-backed volume has different accounting semantics and is not ordinary reclaimable clean disk cache.
</details>

<details>
<summary>Experiment 4</summary>

Watch `file` fall while `anon` and reclaim counters or events change over time. `max` can increase when the kernel initially rejects a charge, reclaims cache, and then continues without killing a process. Clean file pages can be read from storage again; dirty anonymous pages cannot simply be discarded when swap is unavailable.
</details>

<details>
<summary>Experiment 5</summary>

`max` counts encounters with the hard boundary, not process kills. A container ID change shows that the runtime created a new container and cgroup, so counters cannot be treated as one continuous series. `memory.events` includes descendant events, while `memory.events.local` excludes descendant aggregation.
</details>

<details>
<summary>Experiment 6</summary>

Exit code 137 means SIGKILL, which can have causes other than OOM. Kubelet increments the container restart count inside the Pod; the Deployment replica count remains one. The boundary is the container cgroup's `memory.max`, derived from the memory limit.
</details>

<details>
<summary>Experiment 7</summary>

If a worker dies while PID 1 continues running, the container does not terminate and kubelet has nothing to restart. Cgroup usage aggregates processes, while RSS exposes them individually. To attribute the kill to memcg OOM, combine `memory.events` or `oom_kill`, the former PID, its signal, and the absence of an administrative kill; SIGKILL alone is insufficient.
</details>

<details>
<summary>Experiment 8</summary>

Guaranteed QoS requires equal CPU and memory requests and limits for every container, not only memory values. `oom_score_adj` is the configured adjustment, whereas `oom_score` is the current computed badness. Footprint, memory domain, adjustment, and kernel context mean the QoS label is not an absolute victim order; eviction has its own policy as well.
</details>

<details>
<summary>Experiment 9</summary>

An evicted Pod has an eviction reason and message in Pod status, while `OOMKilled` is a container termination reason. MemoryPressure means a kubelet signal crossed its threshold; it does not prove kernel global OOM. A Deployment creates a replacement Pod after eviction, unlike a kubelet container restart inside the existing Pod. A high educational threshold exercises the policy path with almost no additional RAM usage and preserves a large VM and host safety margin.
</details>
