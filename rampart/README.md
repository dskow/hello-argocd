# Rampart Python agent through Argo CD

Runs a Python app under the Rampart agent (`rampartai/rampart-damper`) in train
mode, on any cluster that Argo CD deploys to.

The agent instruments the Python process it runs in, so a separate sidecar
container would see nothing. Instead, an init container copies the agent into
the app's pod and the app starts through `launch.py`.

| Path | Contents |
| --- | --- |
| `base/` | The launcher, shared by every app |
| `example-hello/` | Working example: the hello app with the agent |
| `example-hello/agent-patch.yaml` | The patch to copy for another app |
| `python-train.config` | Agent configuration to load on the Rampart server |

## What the app needs

- Python 3.13 or older. The agent uses parts of `ast` that 3.14 removed.
- `langchain>=0.3,<0.4` installed in the app image, even if the app does not use
  it. The agent imports it but its image does not include it.
- amd64 nodes, and about 150 MiB more memory.
- Outbound access to the Rampart server's port, `registry-1.docker.io` for the
  agent image, and GitHub if you use `base/` remotely.

**Data leaves the cluster.** The agent sends the app's file, network and process
activity, with arguments and stack traces, to the Rampart server. The cluster's
owner should agree to that first.

## 1. Set up the Rampart server

Train mode is set on the server, not in Kubernetes. Whoever administers it does
this once per app, with a DEVOPS key saved in `devops.key`:

```powershell
$r = '--endpoint=https://RAMPART_SERVER:24667', '--key=devops.key'
$c = '--workspace=WORKSPACE', '--context=CONTEXT'
rampart-helper @r create context @c
rampart-helper @r create config @c --config=python-train -f python-train.config
rampart-helper @r bind config @c --config=python-train
rampart-helper @r create behavior @c --behavior=CONTEXT-model
rampart-helper @r bind behavior @c --behavior=CONTEXT-model
rampart-helper @r create key @c --api-type=PRODUCTION --user=USER --expiresOn=MMDDYYYY -f agent.key
```

These commands were read from the tool's source and have not been run against a
server. Delete both key files when you are done. The agent gets the PRODUCTION
key, never the DEVOPS one.

## 2. Test with the hello app

Push this repo to GitHub, then run this and enter the server and key when asked:

```powershell
.\scripts\deploy-rampart-test.ps1
kubectl -n hello-rampart logs deploy/hello -c hello | Select-String launch
```

Expect `[launch] Rampart agent mode: train`. The app runs in its own namespace,
next to the plain `hello` app.

To remove it:

```powershell
kubectl -n argocd delete application hello-rampart
```

## 3. Hand over to another Argo CD

The app's owner does this in their own Git repo. It assumes a Kustomize app; for
a Helm chart, add the fields from `agent-patch.yaml` to its Deployment template.

1. Build the app image to meet "What the app needs" above.
2. Copy `example-hello/agent-patch.yaml` next to the app's `kustomization.yaml`
   and edit the lines marked `CHANGE`.
3. Add to `kustomization.yaml`, with a full 40-character commit hash as the `ref`:

   ```yaml
   resources:
     - https://github.com/dskow/hello-argocd//rampart/base?ref=COMMIT
   patches:
     - path: agent-patch.yaml
   ```

   If their Argo CD cannot reach GitHub, copy the `base/` folder instead.
4. Create the secret in the app's namespace. This is Bash; it keeps the key out
   of files and shell history:

   ```bash
   read -rs KEY
   printf %s "$KEY" | kubectl -n NAMESPACE create secret generic rampart-agent \
     --from-literal=server-url=https://RAMPART_SERVER:24667 \
     --from-file=api-key=/dev/stdin
   unset KEY
   ```

   Or have their secret manager create `rampart-agent` with keys `server-url`
   and `api-key`. Never commit it.
5. Commit and push. Argo CD does the rest.

To remove the agent, take out the resource and the patch.

## If the pod does not start

The launcher checks the server's configuration before it starts the app, and
prints the reason as `[launch] ERROR`.

| Message | Fix |
| --- | --- |
| `in 'enforce' mode, expected 'train'` | Bind the train configuration to the context |
| `rejected the request (HTTP 403)` | Wrong or expired key, or not a PRODUCTION key |
| `cannot reach the Rampart server` | Open outbound access to the server's port |
| `lacks RuntimeConfig.soaComponentType` | Load `python-train.config` as it is here |
| `No module named 'langchain'` | Install it in the app image |

The app depends on the Rampart server to start. The mode is checked only at
start, so a later change on the server is not caught until the pod restarts.
