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
this once per app with a DEVOPS key, which the script asks for. First see what
the key can access; this changes nothing:

```powershell
.\scripts\setup-rampart-server.ps1
```

Then create the context, train configuration and behavior model. The workspace
must already exist. Nothing changes until you type `yes`:

```powershell
.\scripts\setup-rampart-server.ps1 -Workspace WORKSPACE -Context CONTEXT
```

The agent needs a PRODUCTION key for that context, never the DEVOPS one. Add
`-StoreAgentKey` to create one and store it in this repo's test cluster. For
another cluster, the Rampart administrator creates a separate context and key.

## 2. Test with the hello app

Push this repo to GitHub, then run this and enter the server and key when asked.
Add `-KeepSecret` if you used `-StoreAgentKey`:

```powershell
.\scripts\deploy-rampart-test.ps1
kubectl -n hello-rampart logs deploy/hello -c hello | Select-String launch
```

Expect `[launch] Rampart agent mode: train`. The app runs in its own namespace,
next to the plain `hello` app.

To stop it and keep the API key in the cluster, run this. Start it again with
`deploy-rampart-test.ps1 -KeepSecret`:

```powershell
.\scripts\stop-rampart-test.ps1
```

To remove it, including its namespace and the stored API key:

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

## Log messages you can ignore

| Message | Meaning |
| --- | --- |
| `save_code_to_cache] ERROR: OSError` | The container's file system is read-only, so the agent cannot save its instrumented code. It uses it from memory; only startup is slower |
| `could not find spec` | An optional package is not installed |
| One `SSLError ... Retrying` at startup | The agent's connection is copied into gunicorn's workers, and it reconnects. Look into it if it keeps repeating |
