#!/bin/bash
# Creates the cluster user dev-user (group webapp-devs), gives it its RBAC rights
# and adds it to your kubeconfig as context dev-user@k8s-lab.
# Run it from Task-3/rbac/ as admin (context minikube). Works in Git Bash and Linux.
set -euo pipefail
cd "$(dirname "$0")"

kubectl config use-context minikube

# 1. Private key + certificate signing request (CN = user, O = group)
openssl genrsa -out dev-user.key 2048
MSYS_NO_PATHCONV=1 openssl req -new -key dev-user.key -out dev-user.csr -subj "/CN=dev-user/O=webapp-devs"

# 2. Send the CSR to Kubernetes, approve it, save the signed certificate
kubectl delete csr dev-user --ignore-not-found
CSR_B64=$(base64 < dev-user.csr | tr -d '\n')
sed "s|<BASE64_OF_dev-user.csr>|${CSR_B64}|" dev-user-csr.yaml | kubectl apply -f -
kubectl certificate approve dev-user
# The signer needs a few seconds: wait until .status.certificate is filled in
CERT=""
for _ in $(seq 1 60); do
  CERT=$(kubectl get csr dev-user -o jsonpath='{.status.certificate}')
  [ -n "$CERT" ] && break
  sleep 2
done
[ -n "$CERT" ] || { echo "CSR dev-user was not signed in time" >&2; exit 1; }
echo "$CERT" | base64 -d > dev-user.crt
kubectl get csr dev-user

# 3. Rights: Role + RoleBinding in webapp-stack, ClusterRole + ClusterRoleBinding for PVs
kubectl apply -f 01-role.yaml -f 02-rolebinding.yaml -f 03-clusterrole.yaml -f 04-clusterrolebinding.yaml
echo "can create deployments in webapp-stack: $(kubectl auth can-i create deployments -n webapp-stack --as dev-user)"
echo "can create persistentvolumes:           $(kubectl auth can-i create persistentvolumes --as dev-user)"
echo "can get nodes:                          $(kubectl auth can-i get nodes --as dev-user || true)"

# 4. kubeconfig: cluster k8s-lab + user dev-user + context dev-user@k8s-lab
SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
kubectl config set-cluster k8s-lab --server="$SERVER" \
  --certificate-authority="$HOME/.minikube/ca.crt" --embed-certs=true
kubectl config set-credentials dev-user \
  --client-certificate=dev-user.crt --client-key=dev-user.key --embed-certs=true
kubectl config set-context dev-user@k8s-lab --cluster=k8s-lab --user=dev-user --namespace=webapp-stack
kubectl config use-context dev-user@k8s-lab

kubectl config get-contexts
kubectl auth whoami
