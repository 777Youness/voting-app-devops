#!/bin/bash
set -euxo pipefail

# 1. Install k3s (Traefik disabled: we use NodePorts and save RAM)
curl -sfL https://get.k3s.io | INSTALL_K3S_EXEC="server --disable traefik --write-kubeconfig-mode 644" sh -
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

# 2. Wait until the node is Ready
until kubectl get nodes 2>/dev/null | grep -q " Ready"; do sleep 5; done

# 3. Deploy the app straight from GitHub
kubectl create namespace voting-app
kubectl create secret generic db-credentials -n voting-app \
  --from-literal=POSTGRES_USER=postgres --from-literal=POSTGRES_PASSWORD=postgres
kubectl apply -f https://raw.githubusercontent.com/777Youness/voting-app-devops/main/k8s/voting-app.yaml