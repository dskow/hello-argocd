# hello-argocd

A hello world Python app on EKS, deployed by Argo CD and served through Istio.

```
Git repo -> Argo CD -> root app -> 0 istio-base     CRDs
                                   1 istiod         control plane
                                   2 istio-ingress  gateway proxy
                                   3 hello          app with Istio sidecar
```

| Path | Contents |
| --- | --- |
| `app/` | Flask app, tests, Dockerfile |
| `cluster/cluster.yaml` | eksctl config: EKS 1.35, two t3.medium nodes, us-gov-west-1 |
| `argocd/install/` | Argo CD 3.6.7 plus the health check that sync waves need |
| `argocd/root.yaml` | The one Application that creates the others |
| `argocd/apps/` | Applications for Istio 1.32.2 and the app |
| `k8s/` | App manifests, Istio routing, strict mutual TLS |
| `scripts/` | Create, install and tear down |
| `rampart/` | Run a Python app under the Rampart agent, here or on another Argo CD |
| `rampart-crs/` | Watch kernel activity with Tetragon and the Rampart sensor, here or on another Argo CD |

The gateway is a private ClusterIP service, reached with `kubectl port-forward`.

## Deploy

Commands are for PowerShell, run from this folder. AWS bills for the cluster
from step 3 until you delete it.

### 1. Install tools and sign in

```powershell
winget install -e --id Amazon.AWSCLI
winget install -e --id eksctl.eksctl
```

Open a new terminal, sign in to AWS (`aws configure sso` or `aws configure`),
select the profile it created in every terminal you use, and check the account:

```powershell
$env:AWS_PROFILE = "YOUR_PROFILE"
aws sts get-caller-identity
```

### 2. Push to GitHub

Argo CD pulls from <https://github.com/dskow/hello-argocd>. Create that repo
empty, then commit and push this folder to `main`.

### 3. Create the cluster and push the image

See what would be created, then create it:

```powershell
.\scripts\create.ps1 -DryRun
.\scripts\create.ps1
```

This creates the ECR repository, builds and pushes the image, creates the
cluster and points kubectl at it. It is safe to run again. The AWS account is
the one you are signed in to; check it in the output before you confirm. Use
`-AwsProfile NAME` for a different AWS profile.

### 4. Install Argo CD and hand over

```powershell
.\scripts\install-argocd.ps1
kubectl -n argocd get applications -w
```

The script gives Argo CD the ECR registry address directly in the cluster. This
repo is public, so the AWS account ID is never written to a file here.

Wait for all five applications to show `Synced` and `Healthy`.

### 5. Open it

```powershell
kubectl -n istio-ingress port-forward svc/istio-ingress 8080:80
```

The app is at <http://localhost:8080>.

For the Argo CD UI at <https://localhost:8443> (self-signed certificate, user
`admin`), run:

```powershell
kubectl -n argocd port-forward svc/argocd-server 8443:443
```

Get the initial password with:

```powershell
$p = kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}'
[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($p))
```

## Release a change

Set a new `newTag` in `k8s/kustomization.yaml`, run `.\scripts\create.ps1` to
build and push that image, then commit and push. Argo CD polls Git every few minutes. Manual `kubectl` edits are reverted.

## Make it public

Set `service.type` to `LoadBalancer` in `argocd/apps/templates/istio-ingress.yaml` and
push. Add TLS to the Gateway in `k8s/istio.yaml` before using it for anything
real. `teardown.ps1` removes the load balancer along with the cluster.

## Delete everything

```powershell
.\scripts\teardown.ps1 -DryRun
.\scripts\teardown.ps1
```

This permanently deletes the cluster and the ECR repository with its images. Add
`-KeepRepository` to keep the images.
