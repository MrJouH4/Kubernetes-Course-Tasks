# 🗄️ Task Session 3 & 4: MySQL Read Replicas, RBAC, NetworkPolicy & Helm

## 📌 Overview
This folder grows the Task 2 stack (FastAPI + MySQL in `webapp-stack`):

- ✍️📖 **Replication:** MySQL is split into `mysql-write` (1 replica, takes writes) and `mysql-read` (2 replicas, take reads). The read servers copy every change from the write server with GTID replication.
- 🏷️ **New images (`task3`):** `webapp-api:task3` sends writes to `MYSQL_WRITE_HOST` and reads to `MYSQL_READ_HOST`, so the ConfigMap changed.
- 👤 **RBAC:** everything is installed by a new cluster user `dev-user` (group `webapp-devs`) that only has rights in `webapp-stack` (plus PVs).
- 🛡️ **NetworkPolicy:** port 3306 on the MySQL Pods is open only to the app and to the MySQL Pods themselves (replication).
- ⎈ **Helm:** everything is packaged as one chart, `webapp-stack`, installed as release `webapp`.

![Architecture](images/architecture.png)

---

## 📁 Folder Layout

```
Task-3/
├── webapp/                  # FastAPI app, image webapp-api:task3 (provided by the course)
├── mysql/                   # MySQL image webapp-mysql:task3 with source/replica roles (provided)
├── rbac/
│   ├── create-dev-user.sh   # Steps 3-5 in one script: key, CSR, approve, RBAC, kubeconfig
│   ├── dev-user-csr.yaml    # CertificateSigningRequest template
│   ├── 01-role.yaml         # Role webapp-developer (namespace webapp-stack)
│   ├── 02-rolebinding.yaml  # RoleBinding webapp-developer-binding -> User dev-user
│   ├── 03-clusterrole.yaml  # ClusterRole pv-manager (PVs have no namespace)
│   └── 04-clusterrolebinding.yaml
├── manifests/               # Steps 6-11: plain YAML (reference only, Helm installs them)
│   ├── 01-secret.yaml       # + replication-password
│   ├── 02-configmap.yaml    # MYSQL_HOST -> MYSQL_WRITE_HOST / MYSQL_READ_HOST
│   ├── 03-pv-pvc.yaml
│   ├── 04-mysql-write.yaml  # subPath: write
│   ├── 05-mysql-read.yaml   # subPathExpr: read/$(POD_NAME)
│   ├── 06-webapp.yaml       # image webapp-api:task3
│   ├── 07-networkpolicy.yaml
│   └── 08-ingress.yaml
├── webapp-stack/            # Step 12: the Helm chart
│   ├── Chart.yaml
│   ├── values.yaml
│   └── templates/           # the same objects as manifests/, with {{ .Values... }}
└── images/                  # screenshots
```

### Helm values

| Value | Default |
|-------|---------|
| `app.replicaCount` / `mysql.write.replicaCount` / `mysql.read.replicaCount` | `2` / `1` / `2` |
| `app.image` | `webapp-api:task3` |
| `mysql.write.image` / `mysql.read.image` | `webapp-mysql:task3` |
| `storage.pv.size` / `storage.pvc.size` | `2Gi` / `2Gi` |
| `storage.pv.node` | `minikube-m02` |
| `mysql.auth.*` | root, app and replication passwords |

---

## 🚀 Steps

### 1. Prepare the cluster (admin)

```bash
minikube start
kubectl get pods -n kube-system -l k8s-app=calico-node     # Calico is needed for the NetworkPolicy

kubectl config use-context minikube
kubectl delete -n webapp-stack ingress/webapp-ingress \
  deploy/webapp-api deploy/mysql svc/webapp-api svc/mysql \
  configmap/webapp-config secret/mysql-secret pvc/mysql-pvc
kubectl delete pv mysql-pv
MSYS_NO_PATHCONV=1 minikube ssh -n minikube-m02 -- sudo rm -rf /data/webapp-mysql
MSYS_NO_PATHCONV=1 minikube ssh -n minikube-m02 -- ls -la /data      # must be empty
```

Helm can't take over objects it didn't create, and the write server must start with an empty data folder, so the Task 2 objects go away. The namespace stays.

> ⚠️ **Git Bash on Windows:** without `MSYS_NO_PATHCONV=1`, Git Bash turns `/data/webapp-mysql` into `C:/Program Files/Git/data/webapp-mysql` before minikube sees it, so `rm -rf` silently deletes nothing. MySQL then starts on the old Task 2 files and crashes with `data files are corrupt`. Always check with `ls` that the folder is gone.

### 2. Build and load the `task3` images

```bash
cd Task-3
docker build -t webapp-api:task3 ./webapp
docker build -t webapp-mysql:task3 ./mysql
minikube image load webapp-api:task3
minikube image load webapp-mysql:task3
minikube image ls        # task2 and task3 images are both listed
```

### 3–5. Create `dev-user`, give it rights, add it to kubeconfig (admin)

Run the script from Git Bash (or Linux/macOS):

```bash
bash rbac/create-dev-user.sh
```

What it does:

1. `openssl genrsa` creates the private key `dev-user.key`, and `openssl req -subj "/CN=dev-user/O=webapp-devs"` creates the signing request `dev-user.csr`. **CN = user name, O = group.**
2. Sends a `CertificateSigningRequest` (`signerName: kubernetes.io/kube-apiserver-client`, usage `client auth`), approves it, and saves `.status.certificate` as `dev-user.crt`.
3. Applies the Role, RoleBinding, ClusterRole and ClusterRoleBinding in `rbac/`.
4. Adds cluster `k8s-lab`, user `dev-user` and context `dev-user@k8s-lab` (namespace `webapp-stack`) with `--embed-certs=true`, then switches to it.

`dev-user.key`, `.csr` and `.crt` are in `.gitignore`: they are credentials and are never committed.

**Role `webapp-developer` (namespace `webapp-stack`):**

| Resources | Verbs |
|-----------|-------|
| `pods`, `services`, `configmaps`, `secrets`, `persistentvolumeclaims` | all |
| `deployments`, `replicasets` (`apps`) | all |
| `networkpolicies`, `ingresses` (`networking.k8s.io`) | all |
| `pods/log` | get |
| `pods/exec`, `pods/attach`, `pods/portforward` | get, create |
| `events`, `endpoints` | get, list, watch |

**ClusterRole `pv-manager`:** all verbs on `persistentvolumes`.

### 6–11. Write the YAML files

The files in `manifests/` are the plain versions. They are **not applied**: Helm installs them in Step 13. To check one without creating it:

```bash
kubectl apply --dry-run=server -f manifests/04-mysql-write.yaml
```

### 12. Check the Helm chart

```bash
helm lint webapp-stack
helm template webapp webapp-stack -n webapp-stack
```

### 13. Install the chart as `dev-user`

```bash
kubectl config current-context                 # dev-user@k8s-lab
helm install webapp ./webapp-stack -n webapp-stack
kubectl get pods -n webapp-stack -w            # a read replica may restart once
kubectl logs deploy/mysql-read -n webapp-stack
helm list -n webapp-stack
helm status webapp -n webapp-stack
```

Open the app through the Ingress (second terminal, admin context, because `dev-user` has no rights in `ingress-nginx`):

```bash
kubectl --context minikube port-forward -n ingress-nginx svc/ingress-nginx-controller 8080:80
```

---

## 🔍 Verification

Run as `dev-user` unless marked **admin**. On PowerShell use `curl.exe`.

> 💡 **Windows PowerShell 5.1** drops `"` quotes nested inside `'...'` when it calls `kubectl`/`curl.exe`, so MySQL gets broken SQL (`ERROR 1064`) and the API gets broken JSON. Write the inner quotes as `\"`, e.g. check 9: `kubectl exec -n webapp-stack deploy/mysql-read -- sh -c 'mysql -uroot -p\"$MYSQL_ROOT_PASSWORD\" -e \"CREATE DATABASE test\"'` and check 12: `-d '{\"author\":\"student\",\"content\":\"hello\"}'`. The screenshots below were taken this way.

| # | Check | Command | Expected | Screenshot |
|---|-------|---------|----------|------------|
| 1 | Identity | `kubectl auth whoami` | `dev-user`, group `webapp-devs` | `01-whoami.png` |
| 2 | Rights inside | `kubectl auth can-i create ingresses -n webapp-stack` / `kubectl auth can-i create persistentvolumes` | `yes`, `yes` | `02-can-i.png` |
| 3 | No rights outside | `kubectl get nodes` | `Forbidden` | `03-forbidden.png` |
| 4 | Release | `helm list -n webapp-stack` | `webapp`, `deployed` | `04-helm-list.png` |
| 5 | Objects | `kubectl get deploy,svc,pvc,secret,configmap,ingress,networkpolicy -n webapp-stack` | 3 Deployments, 3 Services, PVC, Secret, ConfigMap, Ingress, NetworkPolicy | `05-objects.png` |
| 6 | Replicas & images | `kubectl get deploy -n webapp-stack -o wide` | `2/2`, `1/1`, `2/2`, tag `task3` | `06-deploy-wide.png` |
| 7 | Folders (**admin**) | `MSYS_NO_PATHCONV=1 minikube ssh -n minikube-m02 -- ls /data/webapp-mysql /data/webapp-mysql/read` | `read write`, one folder per read Pod | `07-folders.png` |
| 8 | Replication | `kubectl exec -n webapp-stack deploy/mysql-read -- sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -e "SHOW REPLICA STATUS\G"'` | `Replica_IO_Running: Yes`, `Replica_SQL_Running: Yes` | `08-replica-status.png` |
| 9 | Read-only replica | `kubectl exec -n webapp-stack deploy/mysql-read -- sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -e "CREATE DATABASE test"'` | `ERROR 1290 ... --super-read-only` | `09-read-only.png` |
| 10 | App config | `kubectl exec -n webapp-stack deploy/webapp-api -- env` | `MYSQL_WRITE_HOST`, `MYSQL_READ_HOST`, no `MYSQL_HOST` | `10-app-env.png` |
| 11 | App info | `curl http://localhost:8080/api/info` | `"version": "task3"`, write `read_only: 0`, read `read_only: 1` | `11-api-info.png` |
| 12 | Write / read | `curl -X POST http://localhost:8080/api/messages -H "Content-Type: application/json" -d '{"author":"student","content":"hello"}'` then `curl http://localhost:8080/api/messages` | `written_to: mysql-write-...`, then the message `served_by: mysql-read-...` | `12-write-read.png` |
| 13 | App reaches MySQL | `kubectl exec -n webapp-stack deploy/webapp-api -- python -c "import socket; socket.create_connection(('mysql-write', 3306), 3); print('connected')"` | `connected` | `13-app-connects.png` |
| 14 | Others blocked | `kubectl run nettest -n webapp-stack --rm -it --restart=Never --image=busybox:1.36 -- nc -zv -w 3 mysql-write 3306` | timeout | `14-blocked.png` |
| 15 | Helm values | `helm upgrade webapp ./webapp-stack -n webapp-stack --set app.replicaCount=3` then `kubectl get deploy webapp-api -n webapp-stack` | `3/3` (undo: `helm rollback webapp 1 -n webapp-stack`) | `15-helm-upgrade.png` |

✅ **All 15 checks passed** on minikube v1.37 (3 nodes, Calico) with Helm v4.3. The full terminal output of the run is saved in [verification-output.txt](verification-output.txt).

### 🐛 Problems Hit During the Run (and the Fixes)

| Symptom | Cause | Fix |
|---------|-------|-----|
| `kubectl auth whoami` asked for a username | The script saved the certificate before the cluster signed it, so `dev-user.crt` was empty | `create-dev-user.sh` now waits until `.status.certificate` is filled in |
| MySQL crash loop: `data files are corrupt` | Git Bash turned `/data/webapp-mysql` into a Windows path, so `rm -rf` deleted nothing and MySQL reused broken old files | `MSYS_NO_PATHCONV=1` before `minikube ssh` (see Step 1) |
| MySQL killed during its first start | Creating the data files took ~6 min with 3 servers on one node; the liveness probe (60s) killed MySQL halfway, which corrupts the folder | `startupProbe` with up to 20 min for the first start; liveness only begins after it passes |
| `01-setup.sh: mysql_note: command not found` | The MySQL entrypoint *sources* init scripts only if they are not executable. Docker builds from Windows mark every file executable, so the script ran in its own shell | `COPY --chmod=0644` in `mysql/Dockerfile` |

### 📸 Screenshots

<!-- Put each screenshot in images/ with the name from the table above -->

| # | Screenshot |
|---|-----------|
| 1 | ![whoami](images/01-whoami.png) |
| 2 | ![can-i](images/02-can-i.png) |
| 3 | ![forbidden](images/03-forbidden.png) |
| 4 | ![helm list](images/04-helm-list.png) |
| 5 | ![objects](images/05-objects.png) |
| 6 | ![deployments](images/06-deploy-wide.png) |
| 7 | ![folders](images/07-folders.png) |
| 8 | ![replica status](images/08-replica-status.png) |
| 9 | ![read only](images/09-read-only.png) |
| 10 | ![app env](images/10-app-env.png) |
| 11 | ![api info](images/11-api-info.png) |
| 12 | ![write read](images/12-write-read.png) |
| 13 | ![app connects](images/13-app-connects.png) |
| 14 | ![blocked](images/14-blocked.png) |
| 15 | ![helm upgrade](images/15-helm-upgrade.png) |

---

## 🧠 Key Concepts

- **Replication (GTID):** every transaction on the write server gets a global ID. A new replica asks for every ID it doesn't have yet (`SOURCE_AUTO_POSITION=1`), so it copies all the data by itself. Replicas run with `super_read_only` so nobody can write to them by mistake.
- **Two Services, one label difference:** both MySQL Deployments have `app: mysql`; the extra `role: write` / `role: read` label in each Service selector keeps writes and reads apart.
- **`subPath` / `subPathExpr`:** one PVC, many MySQL servers. Each server needs its own data folder: `write/` for the write server, `read/<pod-name>/` for each read Pod (the name comes from the Downward API).
- **Users in Kubernetes:** there is no User object. A user is anyone presenting a certificate signed by the cluster CA; `CN` is the name and `O` is the group.
- **Role vs ClusterRole:** a Role only works inside its namespace. PVs have no namespace, so they need a ClusterRole.
- **NetworkPolicy:** once a Pod is selected by a policy with `policyTypes: [Ingress]`, all incoming traffic is blocked except what the rules allow. Two items under one `from:` mean OR.
- **Helm:** one chart = all objects as templates + `values.yaml`. Each install/upgrade is a numbered revision (stored as a Secret), so `helm rollback` can go back.

---

## 🧹 Clean Up (optional)

Keep the release for Task 4, or remove it:

```bash
helm uninstall webapp -n webapp-stack
```
