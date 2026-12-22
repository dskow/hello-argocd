# Rampart kernel sensor through Argo CD

Watches programs, connections and file access in chosen namespaces from the
Linux kernel, and reports them to a Rampart server in train mode. It needs no
change to the watched apps.

Two parts run on every node:

1. **Tetragon** (Cilium) hooks the kernel and writes events to
   `/var/log/tetragon/tetragon.log` on the node.
2. **`rampartai/rampart-crs`** reads that log and sends the events to Rampart.
   It cannot change or block anything.

| Path | Contents |
| --- | --- |
| `base/` | The sensor, shared by every cluster |
| `example-hello/tetragon.yaml` | Argo CD Application for Tetragon: which namespaces to export, what to redact |
| `example-hello/rampart-crs.yaml` | Argo CD Application for the sensor |
| `example-hello/kernel-calls.yaml` | The kernel calls to report |
| `crs-train.config` | Sensor configuration to load on the Rampart server |

## Before you install

The cluster's owner should agree to these first:

- **Tetragon has deep access to every node.** It runs as root on the host
  network with `SYS_ADMIN`, and stores its log on the node. Only the namespaces
  in `exportAllowList` are written to that log.
- **Data leaves the cluster as plain text**: program names and full command
  lines, file paths, addresses, and pod and image names. `redactionFilters`
  hides values that follow words such as `password`, `token` or `api-key`,
  bearer tokens, and passwords in URLs. It cannot recognize every secret: for
  example `-p mypass` is sent as is. Add patterns for your programs.

Requirements: amd64 Linux nodes with kernel BTF (Amazon Linux 2023 has it),
about 512 MiB of requested memory and two pods per node, and outbound access to
the Rampart server, `quay.io`, `registry-1.docker.io` and `helm.cilium.io`.
If Tetragon is already installed, do not install a second one: add its settings
from `example-hello/tetragon.yaml` to the existing one.

## 1. Set up the Rampart server

The sensor needs its own context, with a configuration and a behavior model.
Do not share the Python agent's context: its configuration stops the sensor.

    .\scripts\setup-rampart-server.ps1 -Agent crs -Workspace WORKSPACE -Context hello-crs -StoreAgentKey

It asks for a DEVOPS key, shows what it will do, and stores a new PRODUCTION key
in the cluster. By hand: load `crs-train.config`, bind it and an empty behavior
model to a new context, and create a PRODUCTION key for it.

## 2. Test with the hello app

This watches the `hello-rampart` namespace, so deploy that first (see
[../rampart](../rampart/README.md)). Push this repository, then:

    .\scripts\deploy-rampart-crs.ps1 -KeepSecret

Leave out `-KeepSecret` to enter a PRODUCTION key yourself. Then check:

    kubectl get pods -n tetragon
    kubectl get pods -n rampart-crs
    kubectl -n rampart-crs logs ds/rampart-crs | Select-String 'phase|Tetragon Event Queue'

Each line counts the events since the previous one, so `consume` goes above 0
only while the app does something. Events can take half a minute to arrive.

To see that kernel calls carry their pod, which the export filter needs:

    kubectl -n tetragon exec ds/tetragon -c tetragon -- tetra getevents -o compact --namespace hello-rampart

Remove both parts, keeping the key:

    .\scripts\remove-rampart-crs.ps1

## 3. Hand over to another Argo CD

1. Copy `example-hello/` into their repository. In `kustomization.yaml`, replace
   `../base` with
   `https://github.com/dskow/hello-argocd//rampart-crs/base?ref=FULL_COMMIT_HASH`
   (all 40 characters).
2. Set the namespaces to watch, in two places: `exportAllowList` in
   `tetragon.yaml`, and `metadata.namespace` in `kernel-calls.yaml` (one copy of
   that policy per namespace). Without the second, only program starts and exits
   are reported.
3. In `rampart-crs.yaml`, set `repoURL` and `path` to their repository. Their
   Argo CD project must allow `helm.cilium.io`, the namespaces `tetragon` and
   `rampart-crs`, and cluster-wide roles.
4. In namespace `rampart-crs`, create a secret named `rampart-crs` with one key,
   `java.options`, holding these two lines:

       "-Drampart.endpoint=https://RAMPART_SERVER:PORT"
       "-DrampartAgent.apiKey=PRODUCTION_KEY"

   Never put the key in Git, in container arguments (Tetragon records command
   lines) or in `JAVA_TOOL_OPTIONS` (Java prints it).
5. Apply both Applications.

## Good to know

- **Training.** Records include the pod name, so a restarted pod looks new. The
  source port and socket cookie are removed, because they differ on every
  connection.
- **Start order.** The sensor reads only events written after it starts. Restart
  the watched app once the sensor is running, to include its startup.
- **Changed key.** After changing the secret, run
  `kubectl -n rampart-crs rollout restart ds/rampart-crs`.
- **Docker Desktop.** Kernel calls arrive there without a program or pod
  ([Tetragon issue 4883](https://github.com/cilium/tetragon/issues/4883)), so
  the export filter drops them. Program starts still work.

## If it does not work

| What you see | Cause |
| --- | --- |
| Pod waits with `secret "rampart-crs" not found` | Step 1 was not done with `-StoreAgentKey` |
| Pod restarts, log says `Using file based mode of agent. Server connection error` | The server refused the key, or cannot be reached |
| Pod restarts, log ends in `error during RAMPART bootstrapping process` | The context has the wrong configuration, for example the Python agent's |
| `Tetragon monitoring is disabled with path` | Tetragon has not written its log yet; the sensor keeps checking |
| `mapping file '/app/mappings.txt' does not exist`, `No docker heartbeats` | Harmless |
